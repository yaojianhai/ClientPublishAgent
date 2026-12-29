using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;

namespace ClientPublishAgent.Services;

public sealed record DesktopReleasePlan(PluginCommand Command, string Runtime, string Current, string Next,
    string Type, bool HasBaseline)
{
    private string Root => Command.OutputRoot;
    private string Patches => Path.Combine(Root, "OutputPatchPackage");
    public bool IsMacOS => Runtime.StartsWith("osx-", StringComparison.Ordinal);
    public bool HasUpdate => Type != "installer" && Current != Next;
    public bool FullOnly => HasUpdate && !IsMacOS && !HasBaseline;
    public static bool UploadPending(string root, string runtime) =>
        File.Exists(Path.Combine(root, "OutputPatchPackage", $".{runtime}.upload.json"));

    public static bool InstallerPending(string root, string runtime) =>
        File.Exists(Path.Combine(root, "OutputPatchPackage", $".{runtime}.installer.json"));

    public static DesktopReleasePlan Create(PluginCommand command, string runtime, string current, string next,
        string type)
    {
        var root = command.OutputRoot;
        var mac = runtime.StartsWith("osx-", StringComparison.Ordinal);
        if (type != "installer" && InstallerPending(root, runtime))
            throw new InvalidOperationException($"{runtime} 上次升级包已上传，请先点击“补做安装包”。");
        if (type != "installer" && UploadPending(root, runtime))
            throw new InvalidOperationException($"{runtime} 上次升级包尚未上传，请先点击“补传升级包”。");
        var baseline = Path.Combine(root, "OldRelease");
        var hasBaseline = !mac && Directory.Exists(baseline) && Directory.EnumerateFileSystemEntries(baseline).Any();
        if (File.Exists(Path.Combine(root, ".release-pending")))
            throw new InvalidOperationException($"{runtime} 上次提交被中断，请先检查 {root} 中的 .release-pending。");
        if (Directory.Exists(Path.Combine(root, "back_" + next)))
            throw new InvalidOperationException($"{runtime} 已有 {next} 备份，请核对目标版本。");
        if (type != "installer" && !mac && !hasBaseline)
        {
            var history = Path.Combine(root, "OutputPatchPackage");
            if (File.Exists(Path.Combine(history, "oss_config.json")) ||
                Directory.Exists(history) && Directory.EnumerateFiles(history, "*.zip").Any())
                throw new InvalidOperationException($"{runtime} 存在历史升级包，但 OldRelease 缺失或为空。请先恢复已发布的 {current} 基线。");
        }
        if (type != "installer" && !mac && hasBaseline)
        {
            var version = PackagingVersionReader.ReadBaseline(root);
            if (version != current)
                throw new InvalidOperationException($"{runtime} 基线版本为 {version ?? "未知"}，与当前版本 {current} 不符。");
            if (next == current)
                throw new InvalidOperationException($"{runtime} 已有基线，目标版本必须高于当前版本。");
        }
        if (mac && type == "upgrade" && current == next)
            throw new InvalidOperationException("生成 macOS 升级包时，目标版本必须高于当前版本。");
        var plan = new DesktopReleasePlan(command, runtime, current, next, type, hasBaseline);
        foreach (var (_, file) in plan.ExpectedFiles())
            if (File.Exists(file)) throw new InvalidOperationException($"目标文件已存在，未覆盖：{file}");
        return plan;
    }

    private IEnumerable<(string Label, string Path)> ExpectedFiles()
    {
        if (HasUpdate)
            yield return (IsMacOS ? "全量 DMG" : FullOnly ? "完整升级包" : "差分包", Path.Combine(Patches, IsMacOS
                ? $"app_v{Current}_to_v{Next}.dmg" : FullOnly ? $"full_v{Next}.zip" : $"patch_v{Current}_to_v{Next}.zip"));
        if (Type == "upgrade") yield break;
        yield return ("安装包", Path.Combine(Root, InstallerRelativePath(Runtime, Next, Command.Beta)));
    }

    internal static string InstallerRelativePath(string runtime, string version, bool beta)
    {
        var suffix = beta ? "-beta" : "";
        var file = runtime switch
        {
            "win-x64" or "win-arm64" => Path.Combine("setup", version + suffix + ".exe"),
            "osx-x64" or "osx-arm64" => $"WarrenqF1{suffix}-{version}-{runtime}.dmg",
            "linux-x64" => $"warrenqf1{suffix}_{version}_amd64.deb",
            "linux-arm64" => $"warrenqf1{suffix}_{version}_arm64.deb",
            _ => throw new NotSupportedException(runtime)
        };
        return Path.Combine("output", file);
    }

    public string Verify(IProgress<string> log)
    {
        var results = new List<string>();
        void Record(string label, string path)
        {
            var file = new FileInfo(path);
            if (!file.Exists || file.Length == 0) throw new InvalidDataException($"{label} 缺失或为空：{path}");
            var size = $"{file.Length / 1048576d:N1} MiB";
            log.Report($"[{Runtime.Split('-')[1]}] {label} · {size} · {path}");
            results.Add(label + " " + size);
        }
        foreach (var (label, file) in ExpectedFiles()) Record(label, file);
        if (HasUpdate)
        {
            if (InstallerPending(Root, Runtime)) throw new InvalidDataException("升级包已上传，安装包仍待完成。");
            if (UploadPending(Root, Runtime)) throw new InvalidDataException("升级包仍待上传。");
            Record("已上传 ZIP", Path.Combine(Patches, $"{Runtime}-{Next}.zip"));
            var feed = Path.Combine(Patches, IsMacOS ? "mac_app_update.json" : "oss_config.json");
            using var document = JsonDocument.Parse(File.ReadAllText(feed));
            var packet = IsMacOS ? $"app_v{Current}_to_v{Next}.dmg" : FullOnly ? $"full_v{Next}" : $"patch_v{Current}_to_v{Next}";
            var entry = document.RootElement.EnumerateArray().LastOrDefault(x =>
                x.TryGetProperty("Version", out var v) && v.GetString() == Next &&
                x.TryGetProperty("PacketName", out var p) && p.GetString() == packet);
            if (entry.ValueKind != JsonValueKind.Object) throw new InvalidDataException("升级清单缺少对应的版本和文件：" + feed);
            if (FullOnly && PackagingVersionReader.ReadBaseline(Root) != Next)
                throw new InvalidDataException("完整升级包发布后未建立新版本基线。");
            if (IsMacOS && entry.TryGetProperty("Delta", out var delta) && delta.TryGetProperty("Hash", out var hash))
            {
                if (hash.GetString() is not { Length: 64 } value || !value.All(Uri.IsHexDigit))
                    throw new InvalidDataException("macOS 差分清单中的哈希格式无效。");
                Record("差分包", Path.Combine(Patches, $"delta_v{Current}_to_v{Next}-{hash.GetString()}.delta.dmg"));
            }
        }
        else if (Type != "installer")
        {
            if (!IsMacOS && PackagingVersionReader.ReadBaseline(Root) != Next)
                throw new InvalidDataException("未建立目标版本基线，请检查 OldRelease。");
            results.Add(IsMacOS ? "同版本未生成升级包" : "首次建立基线，未生成差分包");
        }
        return string.Join(" · ", results);
    }
}
