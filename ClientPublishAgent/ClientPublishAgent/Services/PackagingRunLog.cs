using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

namespace ClientPublishAgent.Services;

// 子进程直接写入，界面定时取快照，避免对每一行都派发 UI 事件。
public sealed class PackagingRunLog : IProgress<string>, IDisposable
{
    public static string Folder => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "PersonalAgentPlatform", "PackagingLogs");

    private static readonly Regex EscapeCodes = new(@"\x1b\[[0-9;?]*[A-Za-z]");
    private static readonly Regex Secrets = new(@"(?i)(https?://)[^/\s@]+@|((?:token|password|api[_-]?key|authorization|X-JFrog-Art-Api)\s*[:=]\s*)(?:bearer\s+)?[^\s&]+");
    private static readonly Regex ErrorPattern = new(@"失败|错误|异常|无法|error\b|exception\b|fatal:|failed\b", RegexOptions.IgnoreCase);
    private readonly object _gate = new();
    private readonly Queue<(string Line, string Target, bool Error)> _tail = new();
    private readonly Dictionary<string, string> _stages = new();
    private readonly Dictionary<string, PackagingProgress> _progress = new();
    private readonly Stopwatch _clock = Stopwatch.StartNew();
    private StreamWriter? _writer;
    private int _length;
    private bool _changed;
    public string FilePath { get; }
    public string? Warning { get; private set; }

    public PackagingRunLog(string directory, string targets)
    {
        FilePath = Path.Combine(directory, $"{DateTime.Now:yyyyMMdd-HHmmss-fff}-{targets}.log");
        try
        {
            Directory.CreateDirectory(directory);
            _writer = new StreamWriter(new FileStream(FilePath, FileMode.CreateNew, FileAccess.Write,
                FileShare.Read), new UTF8Encoding(false));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Warning = "日志文件不可写：" + e.Message; }
    }

    public void Report(string text)
    {
        var sanitized = Secrets.Replace(EscapeCodes.Replace(text, ""), "$1$2***");
        lock (_gate)
        {
            foreach (var line in sanitized.Split(['\n', '\r'], StringSplitOptions.RemoveEmptyEntries))
            {
                var target = line.StartsWith("[x64] ") ? "x64" : line.StartsWith("[arm64] ") ? "arm64" : "共享";
                var value = line.StartsWith($"[{target}] ") ? line[(target.Length + 3)..] : line;
                if (value.StartsWith("[阶段] ", StringComparison.Ordinal) || value.StartsWith("[结果] ", StringComparison.Ordinal))
                {
                    _stages[target] = value[5..];
                    var now = _clock.Elapsed;
                    foreach (var (arch, progress) in _progress)
                        if (target == "共享" || target == arch) progress.Advance(_stages[target], now);
                }
                var entry = $"{DateTime.Now:HH:mm:ss}  {line}";
                try { _writer?.WriteLine(entry); }
                catch (IOException e) { Warning = "日志写入失败：" + e.Message; CloseFile(); }
                if (entry.Length > 8000) entry = entry[..8000] + "…";
                _tail.Enqueue((entry, target, ErrorPattern.IsMatch(entry)));
                _length += entry.Length;
                while (_tail.Count > 1000 || _length > 100_000) _length -= _tail.Dequeue().Line.Length;
                _changed = true;
            }
        }
    }

    public void Track(string target, PackagingProgress progress)
    {
        lock (_gate) _progress[target] = progress;
    }

    public double Estimate(string target)
    {
        lock (_gate) return _progress.GetValueOrDefault(target)?.Estimate(_clock.Elapsed) ?? 0;
    }

    public void SaveVerified(string target)
    {
        PackagingProgress? progress;
        lock (_gate) _progress.Remove(target, out progress);
        progress?.SaveVerified(_clock.Elapsed);
    }

    public string? Stage(string target)
    {
        lock (_gate) return _stages.GetValueOrDefault(target) ?? _stages.GetValueOrDefault("共享");
    }

    public string? Snapshot(string filter, bool force = false)
    {
        lock (_gate)
        {
            if (!force && !_changed) return null;
            _changed = false;
            return string.Join(Environment.NewLine, _tail.Where(l => filter switch
            {
                "仅错误" => l.Error,
                "x64" or "arm64" => l.Target == filter || l.Target == "共享",
                _ => true
            }).Select(l => l.Line));
        }
    }

    private void CloseFile()
    {
        try { _writer?.Dispose(); }
        catch (IOException e) { Warning = "日志写入失败：" + e.Message; }
        _writer = null;
    }

    public void Dispose() { lock (_gate) CloseFile(); }
}
