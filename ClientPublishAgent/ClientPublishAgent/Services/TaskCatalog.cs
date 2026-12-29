using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;

namespace ClientPublishAgent.Services;

public enum NativeHost { Windows, Linux, MacOS }

public sealed record UpgradeInfo(string Type, string Description)
{
    public const string Mandatory = "强制升级";
    public const string Optional = "可选升级";

    public static string? ValidationError(string? type, string? description)
    {
        if (type is not (Mandatory or Optional)) return "请选择升级类型。";
        if (string.IsNullOrWhiteSpace(description)) return "请填写升级简介，不能只输入空白字符。";
        if (description.Contains('\0')) return "升级简介包含无效字符。";
        return null;
    }

    public static UpgradeInfo Require(UpgradeInfo? info)
    {
        if (ValidationError(info?.Type, info?.Description) is { } message)
            throw new InvalidOperationException("请在手工打包页面配置本次升级。" + message);
        return info! with { Description = info.Description.Trim() };
    }

    public string Summary => $"升级类型　{Type}\n升级简介　{Description}";

    // 为每个打包进程单独传值，多行简介和引号不参与 PowerShell 命令解析。
    public static Dictionary<string, string?> EnvironmentFor(string? source, UpgradeInfo? upgrade) => new()
    {
        ["CLIENT_PUBLISH_SOURCE_DIRECTORY"] = source,
        ["CLIENT_PUBLISH_UPGRADE_TYPE"] = upgrade?.Type switch { Mandatory => "mandatory", Optional => "optional", _ => null },
        ["CLIENT_PUBLISH_UPGRADE_DESCRIPTION"] = upgrade?.Description
    };
}

public sealed record DesktopPackagingOptions(string Architecture, bool PublishAot, string SigningIdentity, string NotaryKeychainProfile, bool UseProductionArtifacts = false, bool Beta = false, UpgradeInfo? Upgrade = null);
public sealed record PluginRequest(string Task, string ScriptsRoot, string RuntimeIdentifier, string CurrentVersion, string NextVersion, string OssHost, string SourceDirectory = "", string PackageType = "upgrade-installer", bool PublishAot = true, string? SigningIdentity = null, string? NotaryKeychainProfile = null, bool? RefreshOpenClaw = null, bool? RefreshNodeModules = null, bool UseProductionArtifacts = false, bool Beta = false, UpgradeInfo? Upgrade = null);
public sealed record PluginCommand(string Executable, IReadOnlyList<string> Arguments, string Directory, string OutputRoot,
    string? ScriptPath = null, string? SourceDirectory = null, bool UseProductionArtifacts = false, bool Beta = false, UpgradeInfo? Upgrade = null);
public interface ITaskPlugin
{
    string Id { get; }
    string Description { get; }
    bool Supports(NativeHost host, string runtime);
    PluginCommand Prepare(PluginRequest request);
}

public static class TaskCatalog
{
    public static string UpgradeUploadPath(bool beta, string runtime) =>
        $"Release_local/WarrenqF1/Updates{(beta ? "-Beta" : "")}/{runtime}/yyyyMM.dd.NNN/";

    public static NativeHost Host => OperatingSystem.IsWindows() ? NativeHost.Windows :
        OperatingSystem.IsMacOS() ? NativeHost.MacOS : NativeHost.Linux;

    public static string GetDesktopArtifactDirectory(string outputRoot, bool useProductionArtifacts = false)
    {
        // Windows 旧配置也允许直接指定公共根目录，此时不能再向上越过项目目录。
        var root = new DirectoryInfo(outputRoot);
        if (Regex.IsMatch(root.Name, @"^(win|osx|linux)-(x64|arm64)$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant))
            root = root.Parent ?? root;
        var cache = Path.Combine(root.FullName, "OpenClaw");
        return useProductionArtifacts ? Path.Combine(cache, "Production") : cache;
    }

    public static string GetBetaRoot(string outputRoot, string runtime)
    {
        // 与 Get-BetaPublishRoot 保持一致。命令行也可能收到已经解析过的 Beta 路径。
        var project = new DirectoryInfo(outputRoot);
        if (project.Name.Equals(runtime, StringComparison.OrdinalIgnoreCase))
            project = project.Parent ?? throw new InvalidDataException("无法确定测试版的输出目录。");
        var path = Path.TrimEndingDirectorySeparator(project.FullName);
        if (project.Parent is null) path = Path.Combine(path, "WarrenqF1");
        if (!path.EndsWith("-Beta", StringComparison.OrdinalIgnoreCase)) path += "-Beta";
        return Path.Combine(path, runtime);
    }

    public static string GetDesktopOutputRoot(string taskId, string scriptsRoot, string runtimeIdentifier, bool beta = false)
    {
        var root = GetConfiguredOutputRoot(taskId, scriptsRoot, runtimeIdentifier);
        return beta ? GetBetaRoot(root, runtimeIdentifier) : root;
    }

    private static string GetConfiguredOutputRoot(string taskId, string scriptsRoot, string runtimeIdentifier)
    {
        var propertyName = taskId switch
        {
            "windows-package" => "RootDirectory",
            "linux-package" => "LinuxRootDirectory",
            "macos-package" => "MacOSRootDirectory",
            _ => throw new ArgumentException("Task does not have a desktop publish output root.", nameof(taskId))
        };
        var fullScriptsRoot = Path.GetFullPath(scriptsRoot);
        var repositoryRoot = Directory.GetParent(fullScriptsRoot)?.Parent?.FullName ?? fullScriptsRoot;
        var root = Path.Combine(repositoryRoot, "publish", runtimeIdentifier);
        var configPath = Path.Combine(fullScriptsRoot, "win-package", "publish-config.json");
        using var config = System.Text.Json.JsonDocument.Parse(File.ReadAllText(configPath));
        if (config.RootElement.TryGetProperty(propertyName, out var configuredRoot) &&
            configuredRoot.ValueKind == System.Text.Json.JsonValueKind.String &&
            !string.IsNullOrWhiteSpace(configuredRoot.GetString()))
        {
            var configuredBase = configuredRoot.GetString()!;
            var isPosixAbsolute = configuredBase.StartsWith("/", StringComparison.Ordinal);
            if (!Path.IsPathFullyQualified(configuredBase) && !isPosixAbsolute)
                throw new InvalidDataException(propertyName + " must be an absolute path.");
            var configuredBaseWithoutSeparator = configuredBase.TrimEnd('/', '\\');
            if (taskId == "windows-package" && runtimeIdentifier == "win-arm64")
            {
                // 旧配置通常已指向 win-x64，保留原有 x64 基线和输出目录。
                if (Path.GetFileName(configuredBaseWithoutSeparator).Equals("win-x64", StringComparison.OrdinalIgnoreCase))
                    return Path.Combine(Path.GetDirectoryName(configuredBaseWithoutSeparator)!, runtimeIdentifier);
                return Path.Combine(configuredBase, runtimeIdentifier);
            }
            root = taskId == "windows-package" || configuredBaseWithoutSeparator.EndsWith(runtimeIdentifier, StringComparison.Ordinal)
                ? configuredBase
                : isPosixAbsolute
                    ? $"{configuredBaseWithoutSeparator}/{runtimeIdentifier}"
                    : Path.Combine(configuredBase, runtimeIdentifier);
        }
        return root;
    }
    public static IReadOnlyList<ITaskPlugin> Plugins { get; } =
    [
        new ScriptPlugin("windows-package", "Windows x64/arm64 · NSIS", "win-package", "publish-upgrade-package-win-x64.ps1", ["win-x64", "win-arm64"], [NativeHost.Windows]),
        new ScriptPlugin("linux-package", "Linux x64/arm64 · 原生 dpkg", "linux-package", "linux-publish&upgrade&package.ps1", ["linux-x64", "linux-arm64"], [NativeHost.Linux]),
        new ScriptPlugin("macos-package", "macOS x64/arm64 · native hdiutil", "mac-package", "mac-publish&upgrade&package.ps1", ["osx-x64", "osx-arm64"], [NativeHost.MacOS]),
        new MarketServerPlugin()
    ];
    public static ITaskPlugin Get(string id) => Plugins.SingleOrDefault(p => p.Id == id) ?? throw new ArgumentException("Unknown plugin.");
    public static string GetDesktopOssHost(string scriptsRoot, string runtimeIdentifier, string explicitHost, bool beta = false)
    {
        if (!string.IsNullOrWhiteSpace(explicitHost)) return explicitHost;
        var configPath = Path.Combine(Path.GetFullPath(scriptsRoot), "win-package", "publish-config.json");
        var config = new WindowsPublishConfigStore(configPath);
        return (beta ? config.TestOssHost : config.OssHost) + "/" + runtimeIdentifier;
    }
    public static void ValidateMacSigning(string? identity, string? profile)
    {
        if (string.IsNullOrWhiteSpace(identity) || identity.Trim() == "-" || string.IsNullOrWhiteSpace(profile))
            throw new InvalidOperationException("macOS 打包必须填写 Developer ID Application 签名身份和 notarytool 钥匙串配置名称。");
    }

    public static void ValidateRequest(PluginRequest request)
    {
        if (request.Task != "marketserver" && request.PackageType?.Trim() != "installer")
            UpgradeInfo.Require(request.Upgrade);
        if (request.Task == "macos-package") ValidateMacSigning(request.SigningIdentity, request.NotaryKeychainProfile);
        if (!Path.IsPathFullyQualified(request.ScriptsRoot)) throw new ArgumentException("Plugin root must be absolute.");
        static Version Parse(string value)
        {
            if (!Regex.IsMatch(value, @"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$") || !Version.TryParse(value, out var version))
                throw new ArgumentException("Version must be x.y.z.");
            return version;
        }
        if (Parse(request.NextVersion) < Parse(request.CurrentVersion)) throw new ArgumentException("Next version cannot be lower than current.");
        if (request.OssHost.Length > 2048 || request.OssHost.Any(char.IsControl)) throw new ArgumentException("Invalid OSS address.");
    }
    public static string RequireCommand(string name)
    {
        foreach (var dir in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator))
        {
            var path = Path.Combine(dir.Trim('"'), name + (OperatingSystem.IsWindows() ? ".exe" : ""));
            if (File.Exists(path)) return Path.GetFullPath(path);
        }
        throw new PlatformNotSupportedException("Required executable not on PATH: " + name);
    }
    private sealed class ScriptPlugin(string id, string description, string folder, string script, string[] runtimes, NativeHost[] hosts) : ITaskPlugin
    {
        public string Id => id;
        public string Description => description;
        public bool Supports(NativeHost host, string runtime) => hosts.Contains(host) && runtimes.Contains(runtime);
        public PluginCommand Prepare(PluginRequest request)
        {
            if (!Supports(Host, request.RuntimeIdentifier)) throw new PlatformNotSupportedException("Invalid native host/runtime combination for " + Id);
            ValidateRequest(request);
            var shell = id == "windows-package" ? PowerShellTaskRunner.ResolvePowerShell() : PowerShellTaskRunner.ResolvePowerShell7();
            if (id == "linux-package" && request.PackageType == "installer") RequireCommand("dpkg-deb");
            if (id == "macos-package")
            {
                RequireCommand("hdiutil");
                RequireCommand("codesign");
                RequireCommand("xcrun");
            }
            var directory = Path.Combine(Path.GetFullPath(request.ScriptsRoot), folder);
            var path = Path.Combine(directory, script);
            if (!File.Exists(path)) throw new FileNotFoundException("Plugin script missing.", path);
            var args = new List<string> { "-NoProfile" };
            var sourceDirectory = string.IsNullOrWhiteSpace(request.SourceDirectory) ? string.Empty : Path.GetFullPath(request.SourceDirectory);
            var packageType = string.IsNullOrWhiteSpace(request.PackageType) ? "upgrade-installer" : request.PackageType.Trim();
            if (OperatingSystem.IsWindows()) args.AddRange(["-ExecutionPolicy", "Bypass"]);
            args.AddRange(["-File", path, "-CurrentVersion", request.CurrentVersion, "-NextVersion", request.NextVersion]);
            if (id != "marketserver" && !string.IsNullOrWhiteSpace(sourceDirectory)) args.AddRange(["-SourceDirectory", sourceDirectory]);
            args.AddRange(["-RuntimeIdentifier", request.RuntimeIdentifier, "-PackageType", packageType]);
            if (id is "windows-package" or "linux-package" or "macos-package")
                args.AddRange(["-PublishAot", request.PublishAot.ToString().ToLowerInvariant()]);
            if (request.UseProductionArtifacts) args.AddRange(["-ArtifactEnvironment", "Production"]);
            if (request.RefreshOpenClaw.HasValue != request.RefreshNodeModules.HasValue)
                throw new ArgumentException("Both artifact download choices must be specified together.");
            if (request.RefreshOpenClaw.HasValue)
            {
                args.AddRange(["-RefreshOpenClaw", request.RefreshOpenClaw.Value.ToString().ToLowerInvariant(),
                    "-RefreshNodeModules", request.RefreshNodeModules!.Value.ToString().ToLowerInvariant()]);
            }
            if (id == "macos-package")
                args.AddRange(["-SigningIdentity", request.SigningIdentity!.Trim(),
                    "-NotaryKeychainProfile", request.NotaryKeychainProfile!.Trim()]);
            args.AddRange(["-OssHost", GetDesktopOssHost(request.ScriptsRoot, request.RuntimeIdentifier, request.OssHost, request.Beta)]);
            var root = GetDesktopOutputRoot(id, request.ScriptsRoot, request.RuntimeIdentifier, request.Beta);
            args.AddRange(["-RootDirectory", root]);
            if (request.Beta) args.Add("-Beta");
            return new PluginCommand(shell, args, directory, root, path, sourceDirectory, request.UseProductionArtifacts, request.Beta,
                packageType == "installer" ? null : UpgradeInfo.Require(request.Upgrade));
        }
    }
    private sealed class MarketServerPlugin : ITaskPlugin
    {
        public string Id => "marketserver";
        public string Description => "MarketServer Linux x64 native AOT · Linux clang/.NET SDK required; Windows .bat cross-AOT is not supported";
        public bool Supports(NativeHost host, string runtime) => host == NativeHost.Linux && runtime == "linux-x64";
        public PluginCommand Prepare(PluginRequest request)
        {
            if (!Supports(Host, request.RuntimeIdentifier)) throw new PlatformNotSupportedException(Description);
            ValidateRequest(request);
            RequireCommand("clang");
            var executable = RequireCommand("dotnet");
            var root = Path.GetFullPath(string.IsNullOrWhiteSpace(request.SourceDirectory) ? request.ScriptsRoot : request.SourceDirectory);
            var sourceDirectory = string.IsNullOrWhiteSpace(request.SourceDirectory)
                ? Path.Combine(root, "src")
                : Path.GetFullPath(request.SourceDirectory);
            var project = Path.Combine(sourceDirectory, "WarrenqF1.MarketServer", "WarrenqF1.MarketServer.csproj");
            if (!File.Exists(project)) throw new FileNotFoundException("MarketServer project missing.", project);
            var repositoryRoot = Directory.GetParent(sourceDirectory)?.FullName ?? root;
            var output = Path.Combine(repositoryRoot, "publish", "marketserver", "linux-x64");
            return new PluginCommand(executable, ["publish", project, "--configuration", "Release", "--runtime", "linux-x64",
                "--self-contained", "true", "--output", output, "-p:PublishAot=true", "-p:PublishTrimmed=true", "-p:GLibcVersion=2.28",
                "-p:StripSymbols=true", "-p:DebugSymbols=false", "-p:DebugType=None", "-p:CopyOutputSymbolsToPublishDirectory=false"], sourceDirectory, output,
                SourceDirectory: sourceDirectory);
        }
    }
}
