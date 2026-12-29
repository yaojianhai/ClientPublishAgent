using System;
using System.Collections.Generic;
using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace ClientPublishAgent.Services;

// 每个架构单独计算。脚本切换阶段时锁定已完成的权重，计时只在当前阶段内插值。
public sealed class PackagingProgress
{
    private sealed record Step(string Name, string Key, double Seconds);
    private readonly List<Step> _steps = [];
    private readonly string _path;
    private readonly Dictionary<string, double> _history;
    private int _index = -1;
    private TimeSpan _started;
    private double _completed;
    private double _total;

    public PackagingProgress(DesktopReleasePlan plan, bool aot, bool batch, bool resume,
        bool downloadOpenClaw, bool downloadModules, bool prepared, string directory)
    {
        var windows = plan.Runtime.StartsWith("win-", StringComparison.Ordinal);
        var mac = plan.IsMacOS;
        _path = Path.Combine(directory, $"timings-{plan.Runtime}-{(aot ? "aot" : "jit")}-{(batch ? "batch" : "single")}-{(mac ? "signed" : "plain")}.json");
        _history = ReadHistory();
        void Archives()
        {
            Add("准备共享依赖", 1);
            if (downloadOpenClaw) Add("下载 OpenClaw", 5);
            if (downloadModules) Add("下载 node_modules", 25);
        }

        if (mac && resume)
            Add("继续上次 DMG 公证", 1);
        else
        {
            if (batch)
            {
                Add("拉取源码", 5);
                Archives();
            }
            if (windows)
            {
                Add("检查版本和发布目录", 1);
                if (resume) Add("校验上次编译结果", 4);
            }
            if (!batch) Add("拉取源码", 6);
            Add("校验并安装共享依赖", 1);
            if (!batch) Archives();
            var reuse = prepared && !downloadOpenClaw && !downloadModules;
            Add("部署 OpenClaw 和 Node", reuse ? 3 : 16, reuse ? "-cache" : "-prepare");
            Add("编译主程序", aot ? 230 : 45);
            Add("编译升级程序", aot ? 70 : 8);
            Add("编译启动器", aot ? 15 : 4);
        }

        if (!windows) Add(mac ? "生成 macOS 分发文件" : "生成 Linux 分发文件", 2);
        if (plan.FullOnly) Add("生成完整升级包", 60);
        else if (plan.HasUpdate && !mac) Add("生成差分包", windows ? 290 : 150);
        if (mac)
        {
            if (!resume)
            {
                Add("签名 macOS 应用", 45);
                Add("创建 DMG", 60);
            }
            Add("等待 DMG 公证", 120, resume ? "-resume" : "");
            if (plan.HasUpdate) Add("生成 macOS 升级包", 60);
        }
        else if (plan.Type != "upgrade" && !plan.HasUpdate) AddInstaller(plan.Runtime);
        Add("校验并备份", 8, plan.Type == "installer" ? "-installer" : "");
        if (plan.HasUpdate)
        {
            AddUpload(mac);
            if (plan.Type == "upgrade-installer") AddInstaller(plan.Runtime);
        }
    }

    public PackagingProgress(string runtime, string directory, bool installerOnly = false, bool withInstaller = false)
    {
        _path = Path.Combine(directory, $"timings-{runtime}-upload.json");
        _history = ReadHistory();
        if (!installerOnly) AddUpload(runtime.StartsWith("osx-", StringComparison.Ordinal));
        if (installerOnly || withInstaller) AddInstaller(runtime);
    }

    private void AddInstaller(string runtime)
    {
        if (runtime.StartsWith("osx-", StringComparison.Ordinal)) Add("输出 macOS 安装包", 2);
        else Add("生成安装包", runtime.StartsWith("win-", StringComparison.Ordinal) ? 840 : 80);
    }

    private void AddUpload(bool mac)
    {
        Add("压缩升级文件", mac ? 10 : 3);
        Add("上传升级包", mac ? 90 : 20);
    }

    private void Add(string name, double fallback, string variant = "")
    {
        var key = name + variant;
        var seconds = _history.GetValueOrDefault(key);
        if (seconds is < 0.1 or > 86400) seconds = fallback;
        _steps.Add(new Step(name, key, seconds));
        _total += seconds;
    }

    public void Advance(string stage, TimeSpan now)
    {
        var next = _steps.FindIndex(_index + 1, s => s.Name == stage);
        if (next < 0) return; // 重复、过期或自定义脚本的额外提示
        Record(now);
        // 断点续打可直接进入分发阶段，跳过的编译步骤不写入样本。
        for (var i = Math.Max(0, _index); i < next; i++) _completed += _steps[i].Seconds;
        _index = next;
        _started = now;
    }

    public double Estimate(TimeSpan now)
    {
        if (_index < 0) return 0;
        var current = _steps[_index];
        var ratio = Math.Max(0, (now - _started).TotalSeconds) / current.Seconds;
        // 前 80% 线性估计，超时后逐步放缓，保留余量等待真实阶段完成。
        var fraction = ratio <= .8 ? ratio : .98 - .18 * Math.Exp(- (ratio - .8) / .18);
        var percent = 100 * (_completed + current.Seconds * fraction) / _total;
        return Math.Min(99, Math.Floor(percent * 10) / 10);
    }

    private void Record(TimeSpan now)
    {
        if (_index < 0) return;
        var seconds = (now - _started).TotalSeconds;
        if (seconds is < 0.1 or > 86400) return;
        var key = _steps[_index].Key;
        // 新阶段取首次实测值，随后平滑更新，限制偶发慢速网络等离群值的影响。
        if (_history.TryGetValue(key, out var old) && old is >= 0.1 and <= 86400)
            seconds = .6 * old + .4 * Math.Clamp(seconds, old / 4, old * 4);
        _history[key] = seconds;
    }

    private Dictionary<string, double> ReadHistory()
    {
        try
        {
            if (File.Exists(_path))
            {
                var history = JsonSerializer.Deserialize(File.ReadAllText(_path), TimingJsonContext.Default.Durations) ?? [];
                foreach (var seconds in history.Values)
                    if (!double.IsFinite(seconds)) return [];
                return history;
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { }
        return [];
    }

    // 仅在产物校验成功后调用。历史耗时不可用时仍允许正常发布。
    public void SaveVerified(TimeSpan now)
    {
        if (_index < 0) return;
        Record(now);
        var temporary = _path + "." + Environment.ProcessId + ".tmp";
        try
        {
            File.WriteAllText(temporary, JsonSerializer.Serialize(_history, TimingJsonContext.Default.Durations));
            File.Move(temporary, _path, overwrite: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}

[JsonSerializable(typeof(Dictionary<string, double>), TypeInfoPropertyName = "Durations")]
internal partial class TimingJsonContext : JsonSerializerContext;
