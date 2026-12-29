using System;
using System.ComponentModel;
using System.Collections.Generic;
using System.IO;
using System.Diagnostics;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using ClientPublishAgent.Services;
using ClientPublishAgent.Services.Harness;
using Avalonia.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace ClientPublishAgent.ViewModels;

public partial class ManualPackageTarget(string architecture) : ViewModelBase
{
    public string Architecture { get; } = architecture;
    [ObservableProperty] public partial string Stage { get; set; } = "等待开始";
    [ObservableProperty] public partial bool Busy { get; set; }
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(ProgressLabel))]
    public partial double Progress { get; set; }
    public string ProgressLabel => Progress >= 100 ? "100%" : Progress == 0 ? "0%" : $"约 {Progress:0.#}%";
    [ObservableProperty] public partial bool Failed { get; set; }
    [ObservableProperty, NotifyPropertyChangedFor(nameof(HasPendingTask), nameof(ShowProgress))]
    public partial bool UploadPending { get; set; }
    [ObservableProperty, NotifyPropertyChangedFor(nameof(HasPendingTask), nameof(PendingAction), nameof(ShowProgress))]
    public partial bool InstallerPending { get; set; }
    public bool HasPendingTask => UploadPending || InstallerPending;
    public string PendingAction => InstallerPending ? "补做安装包" : "补传升级包";
    public void RefreshPending(string runtime)
    {
        UploadPending = DesktopReleasePlan.UploadPending(OutputPath, runtime);
        InstallerPending = DesktopReleasePlan.InstallerPending(OutputPath, runtime);
    }
    [ObservableProperty] public partial string OutputPath { get; set; } = "";
    [ObservableProperty, NotifyPropertyChangedFor(nameof(ShowProgress))] public partial bool Selected { get; set; }
    public bool ShowProgress => Selected || HasPendingTask;
    [ObservableProperty] public partial string CurrentVersion { get; set; } = PackagingVersionReader.InitialVersions.CurrentVersion;
    [ObservableProperty] public partial string NextVersion { get; set; } = PackagingVersionReader.InitialVersions.NextVersion;
}

public partial class MainViewModel : ViewModelBase
{
    private readonly PowerShellTaskRunner _runner = new();
    private readonly MacSigningSettingsStore _signingSettings;
    private bool _signingSettingsReady;
    private CancellationTokenSource? _cancellation;

    public string[] Architectures { get; } = ["x64", "arm64"];
    public string[] ReleaseTypes { get; } = ["升级包", "安装包", "升级+安装包"];

    public string SelectedSystem => TaskCatalog.Host switch
    {
        NativeHost.Windows => "Windows",
        NativeHost.MacOS => "macOS",
        _ => "Linux"
    };
    private static readonly bool NativeArm64 = RuntimeInformation.OSArchitecture == Architecture.Arm64;
    public ManualPackageTarget X64 { get; } = new("x64") { Selected = !NativeArm64 };
    public ManualPackageTarget Arm64 { get; } = new("arm64") { Selected = NativeArm64 };
    public bool IsBatch => X64.Selected && Arm64.Selected;
    public bool HasSelection => X64.Selected || Arm64.Selected;
    public string RunLabel => IsBatch ? "并行打包 x64 和 arm64" : HasSelection ? $"打包 {SelectedArchitecture}" : "请选择架构";
    [ObservableProperty, NotifyPropertyChangedFor(nameof(ArtifactEnvironmentLabel))]
    public partial bool UseProductionArtifacts { get; set; }
    public string ArtifactEnvironmentLabel => UseProductionArtifacts ? "生产环境 · Release_local" : "测试环境 · Test_local";
    private string OpenClawArchiveName => UseProductionArtifacts ? "openclaw-master.tgz" : "openclaw-release.tgz";
    partial void OnUseProductionArtifactsChanged(bool value) => UpdateCache();
    [ObservableProperty] public partial bool RefreshOpenClaw { get; set; }
    [ObservableProperty] public partial bool RefreshNodeModules { get; set; }

    // Agent 未指定架构时仍使用单个目标，手工双选时优先使用本机架构。
    private ManualPackageTarget Primary => X64.Selected == Arm64.Selected ? (NativeArm64 ? Arm64 : X64) : X64.Selected ? X64 : Arm64;
    public string SelectedArchitecture
    {
        get => Primary.Architecture;
        set
        {
            if (value is not ("x64" or "arm64")) throw new ArgumentOutOfRangeException(nameof(value));
            X64.Selected = value == "x64";
            Arm64.Selected = value == "arm64";
        }
    }
    private void TargetChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName != nameof(ManualPackageTarget.Selected)) return;
        OnPropertyChanged(nameof(SelectedArchitecture));
        OnPropertyChanged(nameof(HasSelection));
        OnPropertyChanged(nameof(CanStartPackaging));
        OnPropertyChanged(nameof(IsBatch));
        OnPropertyChanged(nameof(UploadHint));
        OnPropertyChanged(nameof(RunLabel));
    }

    [ObservableProperty, NotifyPropertyChangedFor(nameof(RequiresUpgradeInfo), nameof(CanStartPackaging), nameof(UpgradeValidationMessage))]
    public partial string SelectedReleaseType { get; set; } = "升级+安装包";
    public string[] UpgradeTypes { get; } = [UpgradeInfo.Mandatory, UpgradeInfo.Optional];
    [ObservableProperty, NotifyPropertyChangedFor(nameof(CanStartPackaging), nameof(UpgradeValidationMessage))]
    public partial string? SelectedUpgradeType { get; set; }
    [ObservableProperty, NotifyPropertyChangedFor(nameof(CanStartPackaging), nameof(UpgradeValidationMessage))]
    public partial string UpgradeDescription { get; set; } = "";
    public bool RequiresUpgradeInfo => SelectedReleaseType is "升级包" or "升级+安装包";
    public string? UpgradeValidationMessage => RequiresUpgradeInfo
        ? UpgradeInfo.ValidationError(SelectedUpgradeType, UpgradeDescription) : null;
    public bool CanStartPackaging => HasSelection && (SelectedReleaseType == "安装包" ||
        (RequiresUpgradeInfo && UpgradeValidationMessage is null));
    public UpgradeInfo? Upgrade => RequiresUpgradeInfo && SelectedUpgradeType is { } type
        ? new(type, UpgradeDescription?.Trim() ?? "") : null;

    [ObservableProperty, NotifyPropertyChangedFor(nameof(UploadHint))]
    public partial bool IsBeta { get; set; }
    partial void OnIsBetaChanged(bool value)
    {
        CanRetry = false;
        foreach (var target in new[] { X64, Arm64 })
        {
            target.Failed = false;
            target.Stage = "等待开始";
            target.Progress = 0;
        }
        RefreshVersions();
    }
    public string UpdateRepository(ManualPackageTarget? target = null) =>
        TaskCatalog.UpgradeUploadPath(IsBeta, target is null && IsBatch ? "<系统架构>" : GetPluginSelection(target ?? Primary).Runtime);
    public string UploadHint => $"{UpdateRepository()} · 使用 ARTIFACTORY_API_TOKEN。新目录升版时生成完整包，同版本建基线和仅生成安装包时跳过。";
    public string CurrentVersion => Primary.CurrentVersion;
    public string NextVersion => Primary.NextVersion;
    [ObservableProperty] public partial string SigningIdentity { get; set; } = Environment.GetEnvironmentVariable("APPLE_SIGNING_IDENTITY") ?? "";
    [ObservableProperty] public partial string NotaryKeychainProfile { get; set; } = Environment.GetEnvironmentVariable("APPLE_NOTARY_PROFILE") ?? "";
    [ObservableProperty] public partial string SigningSettingsStatus { get; set; } = "";
    [ObservableProperty] public partial bool IsConfirmed { get; set; }
    [ObservableProperty] public partial bool PublishAot { get; set; } = true;
    [ObservableProperty] public partial bool IsRunning { get; set; }
    [ObservableProperty] public partial string Status { get; set; } = "准备就绪";
    [ObservableProperty] public partial string Log { get; set; } = "";

    public string DesktopScriptsDirectory => Path.Combine(AppContext.BaseDirectory, "Scripts", "Desktop");
    public string MarketServerScriptsDirectory => Path.Combine(AppContext.BaseDirectory, "Scripts", "MarketServer");
    public string SourceDirectory => PackagingPathProvider.SourceDirectory;
    public bool IsMacOSSelected => SelectedSystem == "macOS";
    public DesktopPackagingOptions GetDesktopPackagingOptions() => new(SelectedArchitecture, PublishAot, SigningIdentity.Trim(), NotaryKeychainProfile.Trim(), UseProductionArtifacts, IsBeta, Upgrade);
    public MainViewModel() : this(new MacSigningSettingsStore()) { }

    public MainViewModel(MacSigningSettingsStore signingSettings)
    {
        _signingSettings = signingSettings;
        try
        {
            var saved = _signingSettings.Load();
            if (saved is not null)
            {
                SigningIdentity = saved.SigningIdentity ?? throw new InvalidDataException("签名身份缺失。");
                NotaryKeychainProfile = saved.NotaryKeychainProfile ?? throw new InvalidDataException("公证配置名称缺失。");
            }
            _signingSettingsReady = true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException)
        {
            SigningSettingsStatus = "读取 macOS 签名配置失败，自动保存已暂停：" + ex.Message;
        }
        _timer.Tick += (_, _) => UpdateDisplay();
        X64.PropertyChanged += TargetChanged;
        Arm64.PropertyChanged += TargetChanged;
        WindowsPublishConfigStore.ConfigurationChanged += PublishConfigurationChanged;
        RefreshVersions();
        // 仅启动时定位唯一有待办的渠道，手动切换后不抢回选择。
        if (!X64.HasPendingTask && !Arm64.HasPendingTask && OtherPendingHint.Length > 0)
            IsBeta = true;
    }

    partial void OnSigningIdentityChanged(string value) => SaveSigningSettings();
    partial void OnNotaryKeychainProfileChanged(string value) => SaveSigningSettings();

    private void SaveSigningSettings()
    {
        if (!_signingSettingsReady) return;
        try
        {
            _signingSettings.Save(SigningIdentity ?? "", NotaryKeychainProfile ?? "");
            SigningSettingsStatus = "签名身份和公证配置名称已保存到本机。";
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException or ArgumentException)
        {
            SigningSettingsStatus = "保存 macOS 签名配置失败：" + ex.Message;
        }
    }

    private static (string Plugin, string Runtime) GetPluginSelection(ManualPackageTarget target) => TaskCatalog.Host switch
    {
        NativeHost.Windows => ("windows-package", "win-" + target.Architecture),
        NativeHost.MacOS => ("macos-package", "osx-" + target.Architecture),
        NativeHost.Linux => ("linux-package", "linux-" + target.Architecture),
        _ => throw new PlatformNotSupportedException("当前系统不支持手工打包。")
    };

    private void PublishConfigurationChanged() => Dispatcher.UIThread.Post(RefreshVersions);

    [ObservableProperty, NotifyPropertyChangedFor(nameof(HasOtherPending))]
    public partial string OtherPendingHint { get; set; } = "";
    public bool HasOtherPending => OtherPendingHint.Length > 0;

    [RelayCommand]
    private void ShowOtherPending()
    {
        if (!IsRunning && OtherPendingHint.Length > 0) IsBeta = !IsBeta;
    }

    private void RefreshVersions()
    {
        if (IsRunning) return;
        var other = new List<string>();
        foreach (var target in new[] { X64, Arm64 })
        {
            try
            {
                var (plugin, runtime) = GetPluginSelection(target);
                var stable = TaskCatalog.GetDesktopOutputRoot(plugin, DesktopScriptsDirectory, runtime);
                var beta = TaskCatalog.GetBetaRoot(stable, runtime);
                var root = IsBeta ? beta : stable;
                var alternate = IsBeta ? stable : beta;
                if (DesktopReleasePlan.InstallerPending(alternate, runtime)) other.Add(target.Architecture + " 补做安装包");
                else if (DesktopReleasePlan.UploadPending(alternate, runtime)) other.Add(target.Architecture + " 补传升级包");
                target.OutputPath = root;
                target.RefreshPending(runtime);
                (target.CurrentVersion, target.NextVersion) = PackagingVersionReader.GetManualVersions(root, runtime, IsBeta);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or
                InvalidDataException or ArgumentException or NotSupportedException)
            {
                (target.CurrentVersion, target.NextVersion) = PackagingVersionReader.InitialVersions;
                Status = $"{target.Architecture} 自动读取版本失败：{ex.Message}";
            }
        }
        OtherPendingHint = other.Count == 0 ? "" : $"查看{(IsBeta ? "正式版" : "Beta")}待办 · {string.Join("、", other)}";
        UpdateCache();
    }

    private DesktopReleasePlan PrepareTarget(ManualPackageTarget target, string source)
    {
        var (plugin, runtime) = GetPluginSelection(target);
        var current = ParseVersion(target.CurrentVersion, $"{runtime} 当前版本");
        var next = ParseVersion(target.NextVersion, $"{runtime} 目标版本");
        if (next < current) throw new InvalidOperationException($"{runtime} 目标版本不能小于当前版本。");
        var type = SelectedReleaseType switch
        {
            "升级包" => "upgrade",
            "安装包" => "installer",
            "升级+安装包" => "upgrade-installer",
            _ => throw new InvalidOperationException("请选择发布类型。")
        };
        var command = TaskCatalog.Get(plugin).Prepare(new PluginRequest(plugin, DesktopScriptsDirectory, runtime,
            current.ToString(), next.ToString(), "", source, type, PublishAot, SigningIdentity.Trim(), NotaryKeychainProfile.Trim(),
            RefreshOpenClaw: IsBatch ? null : RefreshOpenClaw,
            RefreshNodeModules: IsBatch ? null : RefreshNodeModules, UseProductionArtifacts: UseProductionArtifacts, Beta: IsBeta, Upgrade: Upgrade));
        if (_resume && !IsBatch && TaskCatalog.Host is NativeHost.Windows or NativeHost.MacOS)
            command = command with { Arguments = [.. command.Arguments, "-ResumeFailed"] };
        target.OutputPath = command.OutputRoot;
        return DesktopReleasePlan.Create(command, runtime, current.ToString(), next.ToString(), type);
    }

    private readonly DispatcherTimer _timer = new() { Interval = TimeSpan.FromMilliseconds(150) };
    private readonly Stopwatch _watch = new();
    private PackagingRunLog? _runLog;
    private bool _resume;
    private ManualPackageTarget? _uploadTarget;
    public string[] LogFilters { get; } = ["全部日志", "x64", "arm64", "仅错误"];
    [ObservableProperty] public partial string LogFilter { get; set; } = "全部日志";
    [ObservableProperty] public partial string Elapsed { get; set; } = "00:00";
    [ObservableProperty] public partial string CachePath { get; set; } = "";
    [ObservableProperty] public partial string CacheStatus { get; set; } = "";
    [ObservableProperty] public partial string LogFile { get; set; } = "";
    [ObservableProperty] public partial bool CanRetry { get; set; }
    public string LogFolder => PackagingRunLog.Folder;

    partial void OnLogFilterChanged(string value) => UpdateDisplay(true);

    private void UpdateDisplay(bool force = false)
    {
        if (_runLog is null) return;
        if (_runLog.Snapshot(LogFilter, force) is { } text) Log = text;
        Elapsed = _watch.Elapsed.ToString(_watch.Elapsed.TotalHours >= 1 ? @"hh\:mm\:ss" : @"mm\:ss");
        foreach (var target in new[] { X64, Arm64 })
            if (target.Busy) UpdateTarget(target);
    }

    private void UpdateTarget(ManualPackageTarget target)
    {
        if (_runLog is null) return;
        if (_runLog.Stage(target.Architecture) is { } stage) target.Stage = stage;
        target.Progress = _runLog.Estimate(target.Architecture);
    }

    private void UpdateCache()
    {
        try
        {
            CachePath = TaskCatalog.GetDesktopArtifactDirectory(X64.OutputPath, UseProductionArtifacts);
            string Describe(string file)
            {
                var item = new FileInfo(Path.Combine(CachePath, file));
                return item.Exists && item.Length > 0 ? $"{item.Length / 1048576d:N1} MiB" : "待准备";
            }
            CacheStatus = $"OpenClaw  {Describe(OpenClawArchiveName)}   ·   node_modules  {Describe("node_modules.7z")}";
        }
        catch (Exception e) when (e is IOException or ArgumentException or UnauthorizedAccessException)
        {
            CacheStatus = "无法读取缓存信息";
        }
    }

    public async Task RunAfterConfirmationAsync(bool resume = false, ManualPackageTarget? upload = null)
    {
        if (IsRunning) return;
        IsConfirmed = true;
        _resume = resume;
        _uploadTarget = upload;
        try { await RunCommand.ExecuteAsync(null); }
        finally { IsConfirmed = false; _resume = false; _uploadTarget = null; }
    }

    public void SelectFailed()
    {
        X64.Selected = X64.Failed && !X64.HasPendingTask;
        Arm64.Selected = Arm64.Failed && !Arm64.HasPendingTask;
    }

    private async Task RetryUploadAsync(ManualPackageTarget target, CancellationToken token)
    {
        var (_, runtime) = GetPluginSelection(target);
        var args = new List<string> { "-NoProfile", "-NonInteractive" };
        if (OperatingSystem.IsWindows()) args.AddRange(["-ExecutionPolicy", "Bypass"]);
        args.AddRange(["-File", Path.Combine(DesktopScriptsDirectory, "publish-upgrade-archive.ps1"),
            "-Retry", "-RuntimeIdentifier", runtime, "-RootDirectory", target.OutputPath]);
        var installerOnly = target.InstallerPending;
        var withInstaller = installerOnly;
        if (!installerOnly)
        {
            var path = Path.Combine(target.OutputPath, "OutputPatchPackage", $".{runtime}.upload.json");
            using var pending = JsonDocument.Parse(File.ReadAllText(path));
            withInstaller = pending.RootElement.TryGetProperty("Installer", out var installer) && installer.ValueKind == JsonValueKind.Object;
        }
        _runLog!.Track(target.Architecture, new PackagingProgress(runtime, LogFolder, installerOnly, withInstaller));
        Status = $"{runtime} 正在{target.PendingAction}";
        var code = await _runner.RunProcessAsync(PowerShellTaskRunner.ResolvePowerShell(), args,
            DesktopScriptsDirectory, _runLog, token, logPrefix: target.Architecture);
        target.RefreshPending(runtime);
        if (code != 0 || target.HasPendingTask)
            throw new InvalidOperationException(target.InstallerPending
                ? $"{runtime} 升级包已上传，安装包未完成。" : $"{runtime} 补传未完成，请查看日志。");
        target.Busy = false;
        target.Progress = 100;
        _runLog.SaveVerified(target.Architecture);
        Status = target.Stage = withInstaller ? $"{runtime} 升级包已上传，安装包已完成" : $"{runtime} 升级包已补传";
        if (PackagingVersionReader.GetLatestPatchVersions(target.OutputPath) is { } versions)
        {
            target.CurrentVersion = versions.CurrentVersion;
            target.NextVersion = versions.NextVersion;
        }
    }

    private void Finish(ManualPackageTarget target, DesktopReleasePlan plan, int code)
    {
        UpdateTarget(target);
        target.Busy = false;
        try
        {
            if (code != 0) throw new InvalidOperationException($"脚本退出代码 {code}");
            var details = plan.Verify(_runLog!);
            target.Progress = 100;
            _runLog!.SaveVerified(target.Architecture);
            target.Stage = $"{plan.Next} · {details} · {_watch.Elapsed:mm\\:ss}";
            target.Failed = false;
            if (plan.Type != "installer" || plan.Current == plan.Next)
            {
                target.CurrentVersion = plan.Next;
                try { target.NextVersion = PackagingVersionReader.IncrementVersion(plan.Next); }
                catch (InvalidDataException e) { AppendLog(e.Message); }
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException or InvalidDataException or InvalidOperationException)
        {
            target.Failed = true;
            target.Stage = "失败 · " + (_runLog?.Stage(target.Architecture) ?? "检查产物") + " · " + e.Message;
        }
        AppendLog($"[{target.Architecture}] {target.Stage}");
    }

    [RelayCommand]
    private async Task RunAsync()
    {
        if (IsRunning) return;
        if (!IsConfirmed || (_uploadTarget is null && !HasSelection)) { Status = "请选择架构并确认发布目录及备份。"; return; }
        if (_uploadTarget is null && UpgradeValidationMessage is { } error) { Status = error; return; }
        var targets = _uploadTarget is { } single ? new[] { single } : new[] { X64, Arm64 }.Where(t => t.Selected).ToArray();
        IsRunning = true;
        CanRetry = false;
        IsConfirmed = false;
        _watch.Restart();
        _runLog = new PackagingRunLog(LogFolder, string.Join("-", targets.Select(t => t.Architecture)));
        LogFile = _runLog.FilePath;
        Log = "";
        LogFilter = "全部日志";
        _timer.Start();
        foreach (var target in targets)
        {
            target.Progress = 0;
            target.Failed = false;
            target.Busy = true;
            target.Stage = _uploadTarget is null ? "检查打包配置" : "检查待上传文件";
            AppendLog(_uploadTarget is null ? $"[{target.Architecture}] {SelectedReleaseType} · {target.CurrentVersion} → {target.NextVersion} · AOT {PublishAot}"
                : $"[{target.Architecture}] {target.PendingAction}");
        }
        try
        {
            _cancellation = new CancellationTokenSource();
            var token = _cancellation.Token;
            if (_uploadTarget is not null)
            {
                await RetryUploadAsync(_uploadTarget, token);
                return;
            }
            if (IsMacOSSelected) TaskCatalog.ValidateMacSigning(SigningIdentity, NotaryKeychainProfile);
            var source = SourceDirectory;
            if (!(_resume && IsMacOSSelected))
            {
                PackagingPathProvider.ResolveRepositoryRoot(source);
                foreach (var project in new[] { "WarrenqF1.Desktop/WarrenqF1.Desktop.csproj", "WarrenqF1.Updater/WarrenqF1.Updater.csproj",
                    "OpenClaw/WarrenqF1.OpenClawLauncher/WarrenqAILauncher.csproj" })
                    if (!File.Exists(Path.Combine(source, project))) throw new FileNotFoundException("未找到项目：" + project);
            }
            var plans = targets.Select(t => PrepareTarget(t, source)).ToArray();
            AppendLog($"共享依赖 · {ArtifactEnvironmentLabel} · {OpenClawArchiveName} / node_modules.7z");
            var cache = TaskCatalog.GetDesktopArtifactDirectory(plans[0].Command.OutputRoot, UseProductionArtifacts);
            var downloadOpenClaw = RefreshOpenClaw || !File.Exists(Path.Combine(cache, OpenClawArchiveName));
            var downloadModules = RefreshNodeModules || !File.Exists(Path.Combine(cache, "node_modules.7z"));
            var prepared = File.Exists(Path.Combine(cache, "prepared", "cache.json"));
            foreach (var (target, plan) in targets.Zip(plans))
            {
                _runLog.Track(target.Architecture, new PackagingProgress(plan, PublishAot, IsBatch, _resume,
                    downloadOpenClaw, downloadModules, prepared, LogFolder));
                AppendLog($"[{target.Architecture}] 输出目录：{plan.Command.OutputRoot}");
            }
            if (IsBatch)
            {
                Status = "正在准备共享源码及依赖";
                await _runner.RunDesktopBatchAsync(plans[0].Command, plans[1].Command, RefreshOpenClaw, RefreshNodeModules,
                    _runLog, token, () => Status = "正在并行打包 x64 和 arm64",
                    (arch, code) => Finish(arch == "x64" ? X64 : Arm64, plans[arch == "x64" ? 0 : 1], code));
            }
            else
            {
                var plan = plans[0];
                var command = plan.Command;
                Status = $"正在打包 {SelectedArchitecture}";
                var code = await _runner.RunProcessAsync(command.Executable, ["-NonInteractive", .. command.Arguments],
                    command.Directory, _runLog, token, environment: UpgradeInfo.EnvironmentFor(source, command.Upgrade),
                    logPrefix: SelectedArchitecture);
                Finish(targets[0], plan, code);
            }
            // 成功后目标版本已递增，避免下一版误用本次升级信息。失败重试时保留输入。
            if (RequiresUpgradeInfo && targets.All(t => !t.Failed))
            {
                SelectedUpgradeType = null;
                UpgradeDescription = "";
            }
            Status = targets.All(t => t.Failed) ? "打包失败，请查看错误日志。" :
                targets.Any(t => t.Failed) ? "部分任务失败，可单独重试。" : "已完成 · " + string.Join("  ", targets.Select(t => $"{t.Architecture} {t.Stage}"));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or InvalidDataException or
            InvalidOperationException or ArgumentException or Win32Exception or NotSupportedException or OperationCanceledException)
        {
            Status = ex is OperationCanceledException ? "任务已取消，请检查发布目录。" : "任务未完成 · " + ex.Message;
            foreach (var target in targets.Where(t => t.Busy))
            {
                UpdateTarget(target);
                target.Busy = false;
                target.Failed = true;
                target.Stage = (ex is OperationCanceledException ? "已取消 · " : "未完成 · ") + target.Stage;
            }
        }
        finally
        {
            _watch.Stop();
            _timer.Stop();
            _cancellation?.Dispose();
            _cancellation = null;
            foreach (var target in targets)
            {
                target.RefreshPending(GetPluginSelection(target).Runtime);
                if (target.InstallerPending && target.Failed) target.Stage = "升级包已上传，安装包待完成 · " + target.Stage;
                else if (target.UploadPending && target.Failed) target.Stage = "升级包待补传 · " + target.Stage;
            }
            if (targets.Any(t => t.InstallerPending && t.Failed)) Status += " 升级包已上传，点击“补做安装包”即可，无需重复上传。";
            if (targets.Any(t => t.UploadPending && t.Failed)) Status += " 请点击对应架构的“补传升级包”，无需重新打包。";
            AppendLog($"{Status} · 耗时 {_watch.Elapsed:hh\\:mm\\:ss}");
            UpdateDisplay(true);
            _runLog.Dispose();
            if (_runLog.Warning is { } warning) Status += " · " + warning;
            IsRunning = false;
            CanRetry = (X64.Failed && !X64.HasPendingTask) || (Arm64.Failed && !Arm64.HasPendingTask);
            UpdateCache();
        }
    }

    [RelayCommand]
    private void Cancel() => _cancellation?.Cancel();

    public async Task CloseAsync()
    {
        _cancellation?.Cancel();
        while (IsRunning) await Task.Delay(30);
        WindowsPublishConfigStore.ConfigurationChanged -= PublishConfigurationChanged;
    }

    private static Version ParseVersion(string? value, string label)
    {
        value = value?.Trim() ?? "";
        if (!Regex.IsMatch(value, @"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$") ||
            !Version.TryParse(value, out var version))
            throw new ArgumentException($"{label}必须为三段数字版本号，例如 1.2.3。");
        return version;
    }

    private void AppendLog(string line) => _runLog?.Report(line);
}
