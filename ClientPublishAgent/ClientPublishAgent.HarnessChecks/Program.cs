using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using System.Reflection;
using System.Text;
using System.Text.Json;
using ClientPublishAgent.Services;
using ClientPublishAgent.Services.Harness;
using ClientPublishAgent.ViewModels;
using ClientPublishAgent.Views;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Themes.Fluent;
using Avalonia.Threading;
using Avalonia.VisualTree;
using Microsoft.Agents.AI;
using Microsoft.Extensions.AI;

using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(120));
var ct = timeout.Token;
var root = Path.Combine(AppContext.BaseDirectory, "harness-check-" + Guid.NewGuid().ToString("N"));
var keyName = "HARNESS_CHECK_KEY_" + Guid.NewGuid().ToString("N");
Directory.CreateDirectory(root);
try
{
    Environment.SetEnvironmentVariable(keyName, "local-test-key");
    await using var model = new FakeModel();
    var output = new ConcurrentQueue<string>();
    if (args.Contains("--manual-batch", StringComparer.Ordinal))
    {
        await CheckManualBatchAsync(root, ct);
        return;
    }
    if (args.Contains("--agent-execution-flow", StringComparer.Ordinal))
    {
        await CheckAgentExecutionFlowAsync(model, root, keyName, ct);
        model.AssertHealthy();
        return;
    }
    if (args.Contains("--script-manager", StringComparer.Ordinal))
    {
        CheckScriptManager();
        return;
    }
    if (args.Contains("--packaging-oss", StringComparer.Ordinal))
    {
        CheckPackagingOssHost(root);
        return;
    }
    if (args.Contains("--desktop-output", StringComparer.Ordinal))
    {
        CheckDesktopOutputRoots(root);
        Console.WriteLine("Desktop output root checks passed.");
        return;
    }
    if (args.Contains("--packaging-target", StringComparer.Ordinal))
    {
        await CheckPackagingTargetAsync();
        return;
    }
    if (args.Contains("--packaging-version", StringComparer.Ordinal))
    {
        CheckPackagingVersionReader(root);
        await CheckPackagingVersionDefaultsAsync(root);
        return;
    }
    if (args.Contains("--agent-latest-packaging", StringComparer.Ordinal))
    {
        await CheckAgentLatestPackagingAsync(model, root, keyName, ct);
        model.AssertHealthy();
        return;
    }
    if (args.Contains("--agent-multi-packaging", StringComparer.Ordinal))
    {
        await CheckAgentMultiPackagingAsync(model, root, keyName, ct);
        model.AssertHealthy();
        return;
    }
    if (args.Contains("--agent-packaging-ui", StringComparer.Ordinal))
    {
        await CheckAgentPackagingUiAsync(root, ct);
        return;
    }
    var checkVersionInputs = args.Contains("--packaging-version-ui", StringComparer.Ordinal);
    if (checkVersionInputs || args.Contains("--packaging-ui", StringComparer.Ordinal))
    {
        await CheckPackagingUiAsync(ct, checkVersionInputs);
        return;
    }
    if (args.Contains("--mac-signing-settings", StringComparer.Ordinal))
    {
        await CheckMacSigningSettingsAsync(root);
        return;
    }
    if (args.Contains("--attribution-json", StringComparer.Ordinal))
    {
        CheckRequestSourceAttributionSerialization();
        await CheckSessionSerializationWithoutReflectionAsync(model, root, keyName, ct);
        Console.WriteLine("Request source attribution JSON checks passed.");
        return;
    }
    if (args.Contains("--interactive", StringComparer.Ordinal))
    {
        await CheckInteractiveTasksAsync(model, root, keyName, ct);
        model.AssertHealthy();
        return;
    }
    if (args.Contains("--script-input-ui", StringComparer.Ordinal))
    {
        await CheckScriptInputUiAsync(model, root, keyName, ct);
        model.AssertHealthy();
        return;
    }
    if (args.Contains("--script-input-runner", StringComparer.Ordinal))
    {
        await CheckScriptInputRunnerAsync(root, ct);
        return;
    }
    if (args.Contains("--chat-ui", StringComparer.Ordinal))
    {
        await CheckChatInteractionAsync(model, root, keyName, ct);
        model.AssertHealthy();
        return;
    }
    if (args.Contains("--history-order", StringComparer.Ordinal))
    {
        await CheckChatInteractionAsync(model, root, keyName, ct, historyOrderOnly: true);
        model.AssertHealthy();
        return;
    }
    if (args.Contains("--compaction", StringComparer.Ordinal))
    {
        await CheckCompactionPersistenceAsync(model, output, root, keyName, ct);
        model.AssertHealthy();
        return;
    }
    if (args.Contains("--automatic", StringComparer.Ordinal))
    {
        await CheckAutomaticAsync(model, output, root, keyName, ct);
        model.AssertHealthy();
        return;
    }
    if (args.Contains("--platform", StringComparer.Ordinal))
    {
        await CheckPlatformAsync(model, output, root, keyName, ct);
        model.AssertHealthy();
        return;
    }
    if (args.Contains("--session-approval", StringComparer.Ordinal))
    {
        await CheckSessionApprovalAsync(model, output, root, keyName, ct);
        model.AssertHealthy();
        return;
    }
    if (args.Contains("--terminal-result", StringComparer.Ordinal))
    {
        await CheckTerminalResultAsync(model, output, root, keyName, ct);
        model.AssertHealthy();
        return;
    }
    if (args.Contains("--terminal-loop", StringComparer.Ordinal))
    {
        await CheckTerminalLoopAsync(model, output, root, keyName, ct);
        model.AssertHealthy();
        return;
    }
    Check(new AgentWorkspaceViewModel(new PlatformStore(Path.Combine(root, "empty-cache"))).KeyEnvironmentVariable == "", "no default API key variable");
    CheckHistoryIsolation(root);
    CheckScriptManager();
    CheckDesktopOutputRoots(root);
    try
    {
        using var missing = new HarnessWorkspace(new HarnessSettings(model.Endpoint, "fake-model", keyName + "_MISSING", root), output.Enqueue);
        throw new InvalidOperationException("FAIL: missing configured environment variable accepted");
    }
    catch (InvalidOperationException ex) when (ex.Message.Contains("未找到指定的密钥环境变量")) { }
    using var workspace = new HarnessWorkspace(new HarnessSettings(model.Endpoint, "fake-model", keyName, root), output.Enqueue,
        desktopPackagingOptionsProvider: SampleDesktopOptions);
    await File.WriteAllTextAsync(Path.Combine(root, "publish-config.json"), JsonSerializer.Serialize(new { RootDirectory = root }), ct);
    await WriteScriptAsync(root, "[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'executed.txt'), ($env:CLIENT_PUBLISH_UPGRADE_TYPE + '|' + $env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION))\nWrite-Output 'local-only-secret'\nexit 0", ct);
    await workspace.InitializeAsync(ct);

    model.EnqueueText("hello ", "stream");
    var chunks = new ConcurrentQueue<string>();
    var plain = await workspace.SendAsync("hello", chunks.Enqueue, ct);
    Check(plain.Text == "hello stream" && string.Concat(chunks) == plain.Text && chunks.Count >= 2, "streaming conversation");
    Check(model.Requests.All(r => r.Contains("\"stream\":true")), "model requests streaming");
    Check(!File.Exists(Path.Combine(root, "executed.txt")), "conversation without approval does not execute");

    if (!OperatingSystem.IsWindows())
    {
        Console.WriteLine("SKIP: approval execution, PowerShell and gate checks require Windows.");
    }
    else
    {
        await CheckHarnessAsync(workspace, model, output, root, ct);
        await CheckGateAsync(root, ct);
        await CheckInteractiveTasksAsync(model, root, keyName, ct);
    }
    await CheckPlatformAsync(model, output, root, keyName, ct);
    await CheckAutomaticAsync(model, output, root, keyName, ct);
    await CheckSessionApprovalAsync(model, output, root, keyName, ct);
    model.AssertHealthy();
    Console.WriteLine("All applicable Harness checks passed.");
}
finally
{
    Environment.SetEnvironmentVariable(keyName, null);
    Environment.SetEnvironmentVariable(keyName + "_SECOND", null);
    Directory.Delete(root, true);
}

    static UpgradeInfo SampleUpgrade() => new("可选升级", "小Q 支持批量上传研报。\n支持对比 'A' 与 $B。");

    static DesktopPackagingOptions SampleDesktopOptions() => new("x64", true, "", "", Upgrade: SampleUpgrade());

    static void CheckScriptManager()
    {
        var scripts = Path.Combine(AppContext.BaseDirectory, "Scripts");
        var folder = Path.Combine(scripts, "check-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(folder);
        try
        {
            var file = Path.Combine(folder, "example.ps1");
            var encoding = new UTF8Encoding(true, true);
            File.WriteAllText(file, "original", encoding);
            var viewModel = new ScriptManagerViewModel();
            viewModel.SelectedScript = null;
            var notifications = new List<string?>();
            viewModel.PropertyChanged += (_, e) => notifications.Add(e.PropertyName);
            viewModel.SelectedScript = Path.GetRelativePath(scripts, file);
            Check(viewModel.CanSave && viewModel.ScriptContent == "original" && notifications.Contains(nameof(viewModel.CanSave)), "script editor load and save state notification");
            viewModel.ScriptContent = "modified";
            viewModel.SaveScriptCommand.Execute(null);
            Check(File.ReadAllBytes(file).AsSpan().StartsWith(encoding.Preamble) && File.ReadAllText(file) == "modified", "script editor preserves UTF-8 BOM");
            File.WriteAllText(file, "external", encoding);
            viewModel.RefreshScriptsCommand.Execute(null);
            Check(viewModel.ScriptContent == "external", "script editor refresh reloads selected file");
            viewModel.SelectedScript = Path.Combine("..", Path.GetFileName(folder), "example.ps1");
            Check(!viewModel.CanSave, "script editor blocks paths outside Scripts");
            viewModel.SaveScriptCommand.Execute(null);
            Check(File.ReadAllText(file) == "external", "failed script load cannot overwrite file");
            viewModel.SelectedScript = Path.GetRelativePath(scripts, file);
            File.Delete(file);
            viewModel.SaveScriptCommand.Execute(null);
            Check(!File.Exists(file), "script editor does not recreate a removed file");
        }
        finally
        {
            Directory.Delete(folder, true);
        }
        Console.WriteLine("Script manager checks passed.");
    }

    static void CheckPackagingOssHost(string root)
    {
        var scripts = Path.Combine(root, "oss-config", "Scripts", "Desktop");
        var configPath = Path.Combine(scripts, "win-package", "publish-config.json");
        Directory.CreateDirectory(Path.GetDirectoryName(configPath)!);
        File.WriteAllText(configPath, JsonSerializer.Serialize(new { RootDirectory = "D:\\Publish\\win-x64", LinuxRootDirectory = "/linux", MacOSRootDirectory = "/mac" }));
        var first = new WindowsPublishConfigStore(configPath);
        var stale = new WindowsPublishConfigStore(configPath);
        Check(first.OssHost == WindowsPublishConfigStore.DefaultOssHost, "legacy config defaults to public upgrade base");
        Check(first.TestOssHost == WindowsPublishConfigStore.DefaultTestOssHost, "legacy config defaults to test address");
        first.SaveOssHost("  https://updates.example.test/new/path/  ", " https://beta.example.test/feed/ ");
        stale.SaveLinuxRootDirectory("/new-linux");
        var reloaded = new WindowsPublishConfigStore(configPath);
        Check(reloaded.TestOssHost == "https://beta.example.test/feed", "directory changes preserve beta address");
        try { reloaded.SaveOssHost("https://same.test", "https://same.test/"); throw new Exception("accepted identical channels"); }
        catch (ArgumentException) { }
        try { reloaded.SaveOssHost("https://prod.test", "https://beta.test/win-x64"); throw new Exception("accepted beta runtime suffix"); }
        catch (ArgumentException) { }
        Check(reloaded.OssHost == "https://updates.example.test/new/path" && reloaded.RootDirectory == "D:\\Publish\\win-x64" &&
            reloaded.LinuxRootDirectory == "/new-linux" && reloaded.MacOSRootDirectory == "/mac",
            "address persists and independently saving directories preserves existing settings");
        foreach (var runtime in new[] { "win-x64", "linux-x64", "linux-arm64", "osx-x64", "osx-arm64" })
            Check(TaskCatalog.GetDesktopOssHost(scripts, runtime, "") == "https://updates.example.test/new/path/" + runtime,
                "configured upgrade address includes the selected runtime: " + runtime);
        if (OperatingSystem.IsWindows())
        {
            File.WriteAllText(Path.Combine(scripts, "win-package", "publish-upgrade-package-win-x64.ps1"), "");
            var plugin = TaskCatalog.Get("windows-package").Prepare(new PluginRequest("windows-package", scripts, "win-x64", "1.0.0", "1.0.1", "", Upgrade: SampleUpgrade()));
            var hostArgument = plugin.Arguments.ToList().IndexOf("-OssHost");
            Check(hostArgument >= 0 && plugin.Arguments[hostArgument + 1] == "https://updates.example.test/new/path/win-x64",
                "manual and agent desktop plugin passes the resolved address to the script");
            foreach (var production in new[] { false, true })
            foreach (var beta in new[] { false, true })
            {
                var args = TaskCatalog.Get("windows-package").Prepare(new PluginRequest("windows-package", scripts,
                    "win-x64", "1.0.0", "1.0.1", "", UseProductionArtifacts: production, Beta: beta, Upgrade: SampleUpgrade())).Arguments.ToList();
                var expected = beta ? "https://beta.example.test/feed" : "https://updates.example.test/new/path";
                Check(args.Contains("-Beta") == beta && args.Contains("-ArtifactEnvironment") == production &&
                    (!production || args[args.IndexOf("-ArtifactEnvironment") + 1] == "Production"), "依赖环境与发布渠道应独立传递");
                Check(args.Contains("-OssHost") && args[args.IndexOf("-OssHost") + 1] == expected + "/win-x64",
                    $"production={production}, beta={beta} uses selected environment");
            }
        }
        Check(TaskCatalog.GetDesktopOssHost(scripts, "linux-x64", "http://override.test/custom") == "http://override.test/custom",
            "explicit plugin address is not modified");
        foreach (var invalid in new[] { "", "ftp://example.test/a", "https://user:pass@example.test", "https://example.test/a?token=x", "https://example.test/linux-x64",
            "https://example.test/WIN-X64/", "https://example.test/oss_config.json", "https://example.test/win-x64/oss_config_beta.json" })
        {
            try { reloaded.SaveOssHost(invalid); throw new Exception("FAIL: invalid upgrade base accepted: " + invalid); }
            catch (ArgumentException) { }
        }
        Check(new WindowsPublishConfigStore(configPath).OssHost == "https://updates.example.test/new/path",
            "invalid addresses do not overwrite saved configuration");
        Console.WriteLine("Packaging upgrade address checks passed.");
    }

    static void CheckDesktopOutputRoots(string root)
    {
        var scriptsRoot = Path.Combine(root, "desktop-output-check", "Scripts", "Desktop");
        Directory.CreateDirectory(Path.Combine(scriptsRoot, "win-package"));
        var windowsRoot = Path.Combine(root, "windows-output", "win-x64");
        var linuxRoot = Path.Combine(root, "linux-output");
        var macOSRoot = Path.Combine(root, "macos-output");
        File.WriteAllText(Path.Combine(scriptsRoot, "win-package", "publish-config.json"),
            JsonSerializer.Serialize(new { RootDirectory = windowsRoot, LinuxRootDirectory = linuxRoot, MacOSRootDirectory = macOSRoot }));

        Check(TaskCatalog.GetDesktopOutputRoot("windows-package", scriptsRoot, "win-x64") == windowsRoot,
            "Windows output root uses configured directory");
        Check(TaskCatalog.GetDesktopOutputRoot("windows-package", scriptsRoot, "win-arm64") == Path.Combine(root, "windows-output", "win-arm64"),
            "Windows arm64 uses its own directory beside win-x64");
        Check(TaskCatalog.GetDesktopOutputRoot("linux-package", scriptsRoot, "linux-arm64") == Path.Combine(linuxRoot, "linux-arm64"),
            "Linux output root includes selected runtime");
        Check(TaskCatalog.GetDesktopOutputRoot("macos-package", scriptsRoot, "osx-x64") == Path.Combine(macOSRoot, "osx-x64"),
            "macOS output root includes selected runtime");
        var configPath = Path.Combine(scriptsRoot, "win-package", "publish-config.json");
        var configBefore = File.ReadAllText(configPath);
        foreach (var (task, rid, project) in new[] {
            ("windows-package", "win-x64", Path.Combine(root, "windows-output")),
            ("windows-package", "win-arm64", Path.Combine(root, "windows-output")),
            ("linux-package", "linux-arm64", linuxRoot), ("linux-package", "linux-x64", linuxRoot),
            ("macos-package", "osx-arm64", macOSRoot), ("macos-package", "osx-x64", macOSRoot) })
        {
            var expected = Path.Combine(project + "-Beta", rid);
            Check(TaskCatalog.GetDesktopOutputRoot(task, scriptsRoot, rid, beta: true) == expected &&
                TaskCatalog.GetBetaRoot(expected + Path.DirectorySeparatorChar, rid) == expected &&
                TaskCatalog.GetBetaRoot(project, rid) == expected, rid + " uses a sibling Beta project directory exactly once");
        }
        Check(File.ReadAllText(configPath) == configBefore, "beta output selection does not rewrite production configuration");
        if (OperatingSystem.IsWindows())
            Check(TaskCatalog.GetBetaRoot(@"D:\Publish\WarrenqF1\win-x64\", "win-x64") ==
                @"D:\Publish\WarrenqF1-Beta\win-x64", "configured Windows path with a trailing separator");
        foreach (var rid in new[] { "win-x64", "win-arm64", "linux-x64", "linux-arm64", "osx-x64", "osx-arm64" })
            Check(TaskCatalog.GetDesktopArtifactDirectory(Path.Combine(root, rid) + Path.DirectorySeparatorChar) ==
                Path.Combine(root, "OpenClaw"), rid + " uses the common cache");
        Check(TaskCatalog.GetDesktopArtifactDirectory(root) == Path.Combine(root, "OpenClaw"),
            "a custom output base keeps the cache inside the project");
        File.WriteAllText(Path.Combine(scriptsRoot, "win-package", "publish-config.json"),
            JsonSerializer.Serialize(new { LinuxRootDirectory = "/data/publish" }));
        Check(TaskCatalog.GetDesktopOutputRoot("linux-package", scriptsRoot, "linux-x64") == "/data/publish/linux-x64",
            "Linux POSIX output root preserves its path format");
    }

    static async Task CheckAgentPackagingUiAsync(string root, CancellationToken token)
    {
        if (!OperatingSystem.IsWindows()) throw new PlatformNotSupportedException("This fixture exercises the Windows desktop UI.");
        var completion = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var thread = new Thread(() =>
        {
            try
            {
                AppBuilder.Configure<Application>().UsePlatformDetect().SetupWithoutStarting();
                Application.Current!.Styles.Add(new FluentTheme());
                var manual = new MainViewModel(new MacSigningSettingsStore(Path.Combine(root, "signing.json")));
                var window = new MainWindow { DataContext = manual, ShowInTaskbar = false };
                var workspace = window.FindControl<AgentView>("AgentWorkspace")!;
                var agent = (AgentWorkspaceViewModel)workspace.DataContext!;
                var provider = agent.DesktopPackagingOptionsProvider ?? throw new InvalidOperationException("Manual settings provider missing.");
                manual.SelectedArchitecture = "arm64";
                manual.PublishAot = false;
                manual.SigningIdentity = "test signing identity";
                manual.NotaryKeychainProfile = "test notary profile";
                Check(provider() == new DesktopPackagingOptions("arm64", false, "test signing identity", "test notary profile"),
                    "main window passes current manual packaging settings to the agent");
                manual.SelectedUpgradeType = SampleUpgrade().Type;
                manual.UpgradeDescription = SampleUpgrade().Description;
                Check(provider().Upgrade == SampleUpgrade(), "Agent 应读取手工页面选定的升级类型与简介");
                manual.PublishAot = true;
                manual.SelectedArchitecture = "x64";
                Check(provider().PublishAot && provider().Architecture == "x64", "agent observes later manual setting changes");
                var store = new PlatformStore(Path.Combine(root, "packaging-ui-cache"));
                var isolated = new AgentWorkspaceViewModel(store);
                workspace.DataContext = isolated;
                window.Show();
                window.UpdateLayout();
                var tabs = window.FindControl<TabControl>("MainTabs")!;
                var settings = workspace.FindControl<AgentSettingsView>("SettingsView")!;
                Check(isolated.NeedsSetup && !isolated.IsConnected, "first launch needs only a model connection");
                workspace.FindControl<Button>("SetupModelButton")!.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                window.UpdateLayout();
                Check(settings.IsEffectivelyVisible && settings.FindControl<TextBox>("EndpointInput")!.IsEffectivelyVisible,
                    "first-run shortcut opens the model connection form");
                settings.FindControl<Button>("BackButton")!.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                workspace.FindControl<Button>("SettingsButton")!.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                settings.FindControl<ListBox>("Sections")!.SelectedItem = settings.FindControl<ListBoxItem>("ToolsSection");
                settings.FindControl<ToggleSwitch>("PackagingToggle")!.SetCurrentValue(ToggleSwitch.IsCheckedProperty, true);
                settings.FindControl<ListBox>("Sections")!.SelectedIndex = 2;
                window.UpdateLayout();
                foreach (var (link, target) in new[] { ("PackagingPathsButton", typeof(PackagingPathsView)), ("ManualTasksButton", typeof(MainView)) })
                {
                    settings.FindControl<Button>(link)!.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                    Check(tabs.SelectedItem is TabItem selected && selected.Content?.GetType() == target,
                        link + " opens the existing shared tab");
                    tabs.SelectedIndex = 0;
                    window.UpdateLayout();
                    Check(settings.IsEffectivelyVisible && isolated.EnablePackaging && !isolated.EnableTerminal && !isolated.EnableFiles,
                        "returning from shared tabs preserves edits without granting unrelated tools");
                }
                settings.FindControl<Button>("SaveSettingsButton")!.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                Check(store.LoadProfiles().Single() is { Packaging: true, Terminal: false, Files: false, ScriptsDirectory: "", MarketServerRoot: "" },
                    "desktop packaging can be saved on its own without preset task paths");
                window.Close();
                completion.TrySetResult();
            }
            catch (Exception ex) { completion.TrySetException(ex); }
        });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        await completion.Task.WaitAsync(token);
        thread.Join();
        Console.WriteLine("Agent packaging UI configuration checks passed.");
    }

    static async Task CheckPackagingUiAsync(CancellationToken ct, bool checkVersionInputs)
    {
        if (!OperatingSystem.IsWindows())
        {
            Console.WriteLine("SKIP: live packaging window checks require Windows.");
            return;
        }

        var completion = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var thread = new Thread(() =>
        {
            using var stop = CancellationTokenSource.CreateLinkedTokenSource(ct);
            try
            {
                AppBuilder.Configure<Application>().UsePlatformDetect().SetupWithoutStarting();
                Application.Current!.Styles.Add(new FluentTheme());
                Dispatcher.UIThread.Post(async () =>
                {
                    MainWindow? window = null;
                    try
                    {
                        window = new MainWindow { ShowInTaskbar = false, DataContext = new MainViewModel() };
                        var tabs = window.FindControl<TabControl>("MainTabs")!;
                        if (checkVersionInputs)
                        {
                            var manualTab = tabs.Items.OfType<TabItem>().Single(item => item.Content is MainView);
                            tabs.SelectedItem = manualTab;
                            window.Show();
                            await Dispatcher.UIThread.InvokeAsync(() => { }, DispatcherPriority.Background);
                            var manual = (MainView)manualTab.Content!;
                            var manualModel = (MainViewModel)manual.DataContext!;
                            manualModel.SelectedArchitecture = "x64";
                            var type = manual.FindControl<ComboBox>("UpgradeTypeInput")!;
                            var description = manual.FindControl<TextBox>("UpgradeDescriptionInput")!;
                            var start = manual.FindControl<Button>("StartPackagingButton")!;
                            Check(type.IsEffectivelyVisible && description.IsEffectivelyVisible && !start.IsEnabled &&
                                type.SelectedItem is null, "含升级包时应主动选择升级类型");
                            manualModel.SelectedReleaseType = "安装包";
                            Check(!type.IsEffectivelyVisible && !description.IsEffectivelyVisible && start.IsEnabled,
                                "只制作安装包时应隐藏且豁免升级信息");
                            manualModel.SelectedReleaseType = "升级包";
                            type.SetCurrentValue(ComboBox.SelectedItemProperty, "强制升级");
                            Check(!start.IsEnabled, "仅选择升级类型时不能打包");
                            description.SetCurrentValue(TextBox.TextProperty, "修复兼容性问题");
                            Check(start.IsEnabled && manualModel.GetDesktopPackagingOptions().Upgrade == new UpgradeInfo("强制升级", "修复兼容性问题"),
                                "手工页面选项应传递到打包配置");
                            manualModel.SelectedReleaseType = "升级+安装包";
                            var environment = manual.FindControl<CheckBox>("UseProductionArtifactsInput")!;
                            var testCache = manualModel.CachePath;
                            Check(environment.IsEffectivelyVisible && environment.IsChecked == false &&
                                manualModel.ArtifactEnvironmentLabel.Contains("Test_local"), "manual dependency source defaults to test");
                            environment.SetCurrentValue(CheckBox.IsCheckedProperty, true);
                            Check(manualModel.GetDesktopPackagingOptions().UseProductionArtifacts &&
                                manualModel.ArtifactEnvironmentLabel.Contains("Release_local") &&
                                manualModel.CachePath == Path.Combine(testCache, "Production") &&
                                !manualModel.RefreshNodeModules && !manualModel.RefreshOpenClaw,
                                "production selects a separate cache and is shared by agent packaging");
                            environment.SetCurrentValue(CheckBox.IsCheckedProperty, false);
                            Check(manualModel.CachePath == testCache, "switching back restores the test cache");
                            var betaRelease = manual.FindControl<CheckBox>("BetaReleaseInput")!;
                            var stable = manualModel.X64.OutputPath;
                            var betaRoot = TaskCatalog.GetBetaRoot(stable, "win-x64");
                            betaRelease.SetCurrentValue(CheckBox.IsCheckedProperty, true);
                            await Dispatcher.UIThread.InvokeAsync(() => { }, DispatcherPriority.Background);
                            Check(manualModel.GetDesktopPackagingOptions().Beta && manualModel.X64.OutputPath == betaRoot &&
                                manualModel.Arm64.OutputPath == Path.Combine(Path.GetDirectoryName(betaRoot)!, "win-arm64") &&
                                manual.GetVisualDescendants().OfType<Button>().Any(b => Equals(b.Content, "打开目录") && Equals(b.Tag, betaRoot)),
                                "manual beta switch changes both output paths and the open-directory target");
                            environment.SetCurrentValue(CheckBox.IsCheckedProperty, true);
                            Check(manualModel.X64.OutputPath == betaRoot &&
                                manualModel.UploadHint.StartsWith("Release_local/WarrenqF1/Updates-Beta/win-x64/yyyyMM.dd.NNN/", StringComparison.Ordinal),
                                "dependency selection must not change the release channel");
                            betaRelease.SetCurrentValue(CheckBox.IsCheckedProperty, false);
                            Check(manualModel.X64.OutputPath == stable && manualModel.UseProductionArtifacts &&
                                manualModel.UploadHint.StartsWith("Release_local/WarrenqF1/Updates/win-x64/yyyyMM.dd.NNN/", StringComparison.Ordinal),
                                "stable path restored independently");
                            environment.SetCurrentValue(CheckBox.IsCheckedProperty, false);
                            var openClaw = manual.FindControl<CheckBox>("RefreshOpenClawInput")!;
                            var nodeModules = manual.FindControl<CheckBox>("RefreshNodeModulesInput")!;
                            Check(openClaw.IsEffectivelyVisible && nodeModules.IsEffectivelyVisible &&
                                openClaw.IsChecked == false && nodeModules.IsChecked == false,
                                "x64 shows both dependency choices and defaults to cache reuse");
                            openClaw.SetCurrentValue(CheckBox.IsCheckedProperty, true);
                            Check(manualModel.RefreshOpenClaw && !manualModel.RefreshNodeModules, "OpenClaw can be refreshed independently");
                            var currentVersion = manual.FindControl<TextBox>("CurrentVersionInput")!;
                            var nextVersion = manual.FindControl<TextBox>("NextVersionInput")!;
                            Check(!currentVersion.IsReadOnly && !nextVersion.IsReadOnly, "both manual version inputs are editable");
                            currentVersion.SetCurrentValue(TextBox.TextProperty, "2.3.4");
                            nextVersion.SetCurrentValue(TextBox.TextProperty, "2.3.7");
                            Check(manualModel.CurrentVersion == "2.3.4" && manualModel.NextVersion == "2.3.7",
                                "manual version edits reach the packaging view model");
                            var arm = manual.GetVisualDescendants().OfType<CheckBox>().Single(box => Equals(box.Content, "arm64"));
                            arm.SetCurrentValue(CheckBox.IsCheckedProperty, true);
                            await Dispatcher.UIThread.InvokeAsync(() => { }, DispatcherPriority.Background);
                            window.UpdateLayout();
                            Check(manualModel.IsBatch && manualModel.X64.CurrentVersion == "2.3.4" &&
                                manual.GetVisualDescendants().OfType<Button>().Any(b => Equals(b.Content, "并行打包 x64 和 arm64") && b.IsEffectivelyVisible),
                                "dual selection keeps edits and shows parallel packaging");
                            manualModel.Arm64.CurrentVersion = "1.0.1";
                            Check(manualModel.X64.CurrentVersion == "2.3.4", "arm64 edits preserve x64 versions");
                            Check(openClaw.IsEffectivelyVisible && nodeModules.IsEffectivelyVisible && openClaw.IsChecked == true,
                                "dual selection preserves dependency choices");
                            manualModel.X64.Stage = "生成安装包";
                            manualModel.Arm64.Stage = "编译升级程序";
                            manualModel.X64.Progress = 64.2;
                            manualModel.Arm64.Progress = 28.5;
                            await Dispatcher.UIThread.InvokeAsync(() => { }, DispatcherPriority.Background);
                            var xBar = manual.FindControl<ProgressBar>("X64Progress")!;
                            var armBar = manual.FindControl<ProgressBar>("Arm64Progress")!;
                            Check(xBar.IsEffectivelyVisible && armBar.IsEffectivelyVisible &&
                                !xBar.IsIndeterminate && !armBar.IsIndeterminate && xBar.Value == 64.2 && armBar.Value == 28.5 &&
                                manual.GetVisualDescendants().OfType<TextBlock>().Any(t => t.Text == manualModel.X64.ProgressLabel),
                                "both architectures show independent determinate bars and estimated percentages");
                            manualModel.X64.Progress = 100;
                            Check(xBar.Value == 100 && manualModel.X64.ProgressLabel == "100%" && armBar.Value == 28.5,
                                "a completed target does not finish the other progress bar");
                            Check(manual.GetVisualDescendants().OfType<Button>().Any(b => Equals(b.Content, "打开缓存目录") && b.IsEffectivelyVisible) &&
                                manual.GetVisualDescendants().OfType<Button>().Count(b => Equals(b.Content, "打开目录") && b.IsEffectivelyVisible) == 2,
                                "shared cache and two output paths are accessible");
                            manualModel.Arm64.Failed = true;
                            manualModel.X64.UploadPending = true;
                            manualModel.X64.Failed = true;
                            await Dispatcher.UIThread.InvokeAsync(() => { }, DispatcherPriority.Background);
                            Check(manual.GetVisualDescendants().OfType<Button>().Count(b => Equals(b.Content, "补传升级包") && b.IsEffectivelyVisible) == 1,
                                "only the architecture pending upload offers upload-only retry");
                            manualModel.SelectFailed();
                            Check(!manualModel.X64.Selected && manualModel.Arm64.Selected, "retry only selects failed architectures");
                            manualModel.SelectedArchitecture = "arm64";
                            openClaw.SetCurrentValue(CheckBox.IsCheckedProperty, false);
                            nodeModules.SetCurrentValue(CheckBox.IsCheckedProperty, true);
                            Check(openClaw.IsEffectivelyVisible && nodeModules.IsEffectivelyVisible &&
                                !manualModel.RefreshOpenClaw && manualModel.RefreshNodeModules,
                                "arm64 shows both choices and can refresh node_modules independently");
                            completion.TrySetResult();
                            return;
                        }
                        Check(window.Icon is not null, "main window loads the cross-platform native PNG window icon");
                        var manualPage = tabs.Items.OfType<TabItem>().Single(item => Equals(item.Header, "手工跨平台任务"));
                        tabs.SelectedItem = manualPage;
                        window.Show();
                        await Dispatcher.UIThread.InvokeAsync(() => { }, DispatcherPriority.Background);
                        var production = ((MainView)manualPage.Content!).FindControl<CheckBox>("UseProductionArtifactsInput")!;
                        Check(production.IsEffectivelyVisible && production.Bounds.Width > 0 && production.Bounds.Height > 0,
                            "manual packaging page renders the production environment checkbox");
                        production.SetCurrentValue(CheckBox.IsCheckedProperty, true);
                        var tab = tabs.Items.OfType<TabItem>().Single(item => Equals(item.Header, "升级打包配置"));
                        Check(tab.Content is PackagingPathsView, "main window uses shared packaging paths view");
                        tabs.SelectedItem = tab;
                        await Dispatcher.UIThread.InvokeAsync(() => { }, DispatcherPriority.Background);
                        window.UpdateLayout();
                        var view = (PackagingPathsView)tab.Content!;
                        Check(view.FindControl<StackPanel>("WindowsOutputSection")!.IsVisible, "Windows output directory is visible on Windows");
                        Check(!view.FindControl<StackPanel>("LinuxOutputSection")!.IsVisible, "Linux output directory is hidden on Windows");
                        Check(!view.FindControl<StackPanel>("MacOSOutputSection")!.IsVisible, "macOS output directory is hidden on Windows");
                        tabs.SelectedItem = manualPage;
                        await Dispatcher.UIThread.InvokeAsync(() => { }, DispatcherPriority.Background);
                        Check(production.IsEffectivelyVisible && production.IsChecked == true &&
                            ((MainViewModel)window.DataContext!).GetDesktopPackagingOptions().UseProductionArtifacts,
                            "switching between packaging configuration and manual tasks preserves the chosen environment");
                        completion.TrySetResult();
                    }
                    catch (Exception ex) { completion.TrySetException(ex); }
                    finally { window?.Close(); stop.Cancel(); }
                });
                Dispatcher.UIThread.MainLoop(stop.Token);
            }
            catch (Exception ex) { completion.TrySetException(ex); }
        });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        await completion.Task.WaitAsync(ct);
        thread.Join();
        Console.WriteLine(checkVersionInputs ? "Manual version input checks passed." : "Packaging window visibility checks passed.");
    }

    static async Task CheckMacSigningSettingsAsync(string root)
    {
        foreach (var rid in new[] { "osx-arm64", "osx-x64" })
        {
            var request = new PluginRequest("macos-package", root, rid, "1.0.0", "1.0.1", "", Upgrade: SampleUpgrade());
            foreach (var (identity, profile) in new[] { ("", ""), ("id", " "), ("", "profile"), ("-", "profile") })
            {
                try
                {
                    TaskCatalog.ValidateRequest(request with { SigningIdentity = identity, NotaryKeychainProfile = profile });
                    throw new Exception("Missing macOS signing settings accepted");
                }
                catch (InvalidOperationException e) when (e.Message.Contains("Developer ID Application")) { }
            }
            TaskCatalog.ValidateRequest(request with { SigningIdentity = "id", NotaryKeychainProfile = "profile" });
            var folder = Path.Combine(root, rid);
            var updates = Directory.CreateDirectory(Path.Combine(folder, "OutputPatchPackage")).FullName;
            var old = Directory.CreateDirectory(Path.Combine(folder, "OldRelease")).FullName;
            File.WriteAllText(Path.Combine(old, "generalupdate.manifest.json"), "legacy");
            File.WriteAllText(Path.Combine(updates, "patch_v1.0.1_to_v1.0.2.zip"), "legacy");
            Check(PackagingVersionReader.GetLatestPatchVersions(folder) is null, "Mac ignores the old patch and baseline");
            var plan = DesktopReleasePlan.Create(new PluginCommand("pwsh", [], root, folder, Upgrade: SampleUpgrade()), rid, "1.0.0", "1.0.1", "upgrade");
            Check(plan.HasUpdate && !plan.HasBaseline, "macOS always uses app bundles");
            File.WriteAllText(Path.Combine(updates, "app_v1.0.0_to_v1.0.1.dmg"), "signed fixture");
            Check(PackagingVersionReader.GetLatestPatchVersions(folder) == ("1.0.1", "1.0.2"), "Mac reads DMG history");
        }
        var path = Path.Combine(root, "signing-settings", "settings.json");
        var oldIdentity = Environment.GetEnvironmentVariable("APPLE_SIGNING_IDENTITY");
        var oldProfile = Environment.GetEnvironmentVariable("APPLE_NOTARY_PROFILE");
        try
        {
            Environment.SetEnvironmentVariable("APPLE_SIGNING_IDENTITY", "environment identity");
            Environment.SetEnvironmentVariable("APPLE_NOTARY_PROFILE", "environment profile");
            var first = new MainViewModel(new MacSigningSettingsStore(path));
            Check(first.SigningIdentity == "environment identity" && first.NotaryKeychainProfile == "environment profile" && !File.Exists(path), "initial environment defaults");
            first.SigningIdentity = "Developer ID Application: Example (TEAM123)";
            first.NotaryKeychainProfile = "example-notary";
            Check(first.SigningSettingsStatus.Contains("已保存"), "successful edit reports local persistence");
            await first.CloseAsync();
            var restored = new MainViewModel(new MacSigningSettingsStore(path));
            Check(restored.SigningIdentity == "Developer ID Application: Example (TEAM123)" && restored.NotaryKeychainProfile == "example-notary", "saved values restored instead of environment defaults");
            restored.SigningIdentity = "";
            restored.NotaryKeychainProfile = "";
            await restored.CloseAsync();
            var cleared = new MainViewModel(new MacSigningSettingsStore(path));
            Check(cleared.SigningIdentity == "" && cleared.NotaryKeychainProfile == "", "explicitly cleared values persist");
            await cleared.CloseAsync();
            await File.WriteAllTextAsync(path, "not valid json");
            var invalid = new MainViewModel(new MacSigningSettingsStore(path));
            Check(invalid.SigningSettingsStatus.Contains("读取") && invalid.SigningSettingsStatus.Contains("失败"), "load errors are visible");
            invalid.SigningIdentity = "edited";
            Check(await File.ReadAllTextAsync(path) == "not valid json", "corrupt configuration is not overwritten");
            await invalid.CloseAsync();
            var blocked = new MainViewModel(new MacSigningSettingsStore(Path.Combine(path, "settings.json")));
            blocked.SigningIdentity = "edited";
            Check(blocked.SigningSettingsStatus.Contains("保存") && blocked.SigningSettingsStatus.Contains("失败"), "save errors are visible");
            await blocked.CloseAsync();
        }
        finally
        {
            Environment.SetEnvironmentVariable("APPLE_SIGNING_IDENTITY", oldIdentity);
            Environment.SetEnvironmentVariable("APPLE_NOTARY_PROFILE", oldProfile);
        }
        Console.WriteLine("macOS signing settings checks passed.");
    }

    static async Task CheckPackagingTargetAsync()
    {
        var viewModel = new MainViewModel();
        try
        {
            var expectedSystem = TaskCatalog.Host switch
            {
                NativeHost.Windows => "Windows",
                NativeHost.MacOS => "macOS",
                _ => "Linux"
            };
            var expectedArchitecture = System.Runtime.InteropServices.RuntimeInformation.OSArchitecture switch
            {
                System.Runtime.InteropServices.Architecture.X64 => "x64",
                System.Runtime.InteropServices.Architecture.Arm64 => "arm64",
                _ => "x64"
            };
            Check(viewModel.SelectedSystem == expectedSystem, "manual packaging system is fixed to the current host");
            var linuxPlugin = TaskCatalog.Get("linux-package");
            Check(linuxPlugin.Supports(NativeHost.Linux, "linux-x64") && linuxPlugin.Supports(NativeHost.Linux, "linux-arm64") &&
                !linuxPlugin.Supports(NativeHost.Windows, "linux-x64") && !linuxPlugin.Supports(NativeHost.MacOS, "linux-x64"),
                "Linux packaging accepts only Linux hosts and preserves both target architectures");
            if (OperatingSystem.IsWindows())
            {
                try { linuxPlugin.Prepare(new PluginRequest("linux-package", AppContext.BaseDirectory, "linux-x64", "1.0.0", "1.0.1", "")); throw new Exception("FAIL: Linux packaging started on Windows"); }
                catch (PlatformNotSupportedException) { }
            }
            Check(viewModel.SelectedArchitecture == expectedArchitecture && viewModel.Architectures.SequenceEqual(["x64", "arm64"]),
                "manual packaging offers mainstream architectures and defaults to the current host");
            var alternateArchitecture = expectedArchitecture == "x64" ? "arm64" : "x64";
            viewModel.SelectedArchitecture = alternateArchitecture;
            Check(viewModel.SelectedArchitecture == alternateArchitecture, "manual packaging architecture can be selected");
            Check(viewModel.RequiresUpgradeInfo && !viewModel.CanStartPackaging && viewModel.GetDesktopPackagingOptions().Upgrade is null,
                "升级加安装包默认不预选升级类型");
            viewModel.SelectedReleaseType = "安装包";
            Check(!viewModel.RequiresUpgradeInfo && viewModel.CanStartPackaging, "安装包无需升级信息");
            viewModel.SelectedReleaseType = "升级包";
            viewModel.UpgradeDescription = "测试简介";
            Check(!viewModel.CanStartPackaging, "仅填写升级简介不能开始打包");
            viewModel.SelectedUpgradeType = "可选升级";
            viewModel.UpgradeDescription = " \n\t";
            Check(!viewModel.CanStartPackaging, "升级简介不能全为空白");
            viewModel.UpgradeDescription = "  " + SampleUpgrade().Description + " ";
            Check(viewModel.CanStartPackaging && viewModel.GetDesktopPackagingOptions().Upgrade == SampleUpgrade(),
                "清理简介首尾空白并保留换行");
            viewModel.X64.Selected = viewModel.Arm64.Selected = false;
            Check(!viewModel.CanStartPackaging, "填写升级信息后仍需选择架构");

            var request = new PluginRequest("windows-package", AppContext.BaseDirectory, "win-x64", "1.0.0", "1.0.1", "");
            foreach (var package in new[] { "upgrade", "upgrade-installer" })
            {
                foreach (var invalid in new UpgradeInfo?[] { null, new("未知类型", "测试简介"), new("强制升级", " \n\t") })
                {
                    try
                    {
                        TaskCatalog.ValidateRequest(request with { PackageType = package, Upgrade = invalid });
                        throw new Exception("插件接受了缺失或无效的升级信息");
                    }
                    catch (InvalidOperationException) { }
                }
                TaskCatalog.ValidateRequest(request with { PackageType = package, Upgrade = SampleUpgrade() });
            }
            TaskCatalog.ValidateRequest(request with { PackageType = "installer" });
            TaskCatalog.ValidateRequest(request with { Task = "marketserver", RuntimeIdentifier = "linux-x64" });
            Console.WriteLine("Manual packaging native target checks passed.");
        }
        finally { await viewModel.CloseAsync(); }
    }

    static void CheckPackagingProgress(DesktopReleasePlan first, string root)
    {
        var directory = Directory.CreateDirectory(Path.Combine(root, "timings")).FullName;
        var upgrade = first with { Current = "1.0.1", HasBaseline = true };
        var full = upgrade with { Type = "upgrade-installer" };
        PackagingProgress Create(DesktopReleasePlan plan, bool batch = false, bool resume = false) =>
            new(plan, true, batch, resume, false, false, true, directory);
        static TimeSpan At(int seconds) => TimeSpan.FromSeconds(seconds);
        var baseline = Create(first);
        var patch = Create(upgrade);
        var both = Create(full);
        foreach (var progress in new[] { baseline, patch, both })
            progress.Advance("编译主程序", At(10));
        Check(baseline.Estimate(At(100)) > patch.Estimate(At(100)) && patch.Estimate(At(100)) > both.Estimate(At(100)),
            "baseline, upgrade and combined release exclude skipped work");
        var start = both.Estimate(At(10));
        var middle = both.Estimate(At(100));
        both.Advance("编译主程序", At(100));
        both.Advance("拉取源码", At(101));
        var overtime = both.Estimate(At(9999));
        both.Advance("编译升级程序", At(9999));
        Check(start < middle && middle < overtime && both.Estimate(At(9999)) >= overtime && overtime < 50,
            "slow stages, duplicate and stale logs cannot consume later work or regress progress");
        both.Advance("校验并备份", At(10000));
        var beforeArchive = both.Estimate(At(10000));
        both.Advance("压缩升级文件", At(10001));
        both.Advance("上传升级包", At(10004));
        Check(both.Estimate(At(10004)) > beforeArchive && both.Estimate(At(10004)) < 100, "upload follows backup and gates success");
        var duringUpload = both.Estimate(At(11000));
        both.Advance("生成安装包", At(11000));
        Check(duringUpload < 80 && both.Estimate(At(11100)) > duringUpload, "combined build reserves installer work until upload has finished");
        Check(both.Estimate(At(20000)) is >= 98 and <= 99 && !Directory.EnumerateFiles(directory).Any(),
            "even a long wait cannot indicate success or train timings before verification");
        var retry = Create(full, resume: true);
        retry.Advance("校验上次编译结果", At(1));
        retry.Advance("生成安装包", At(4));
        Check(retry.Estimate(At(4)) > middle && retry.Estimate(At(4)) < 99, "retry advances past reused builds");
        var mac = Create(upgrade with { Runtime = "osx-arm64" }, resume: true);
        mac.Advance("等待 DMG 公证", At(1));
        Check(mac.Estimate(At(1)) < 5 && mac.Estimate(At(10000)) < 90, "notary resume omits compilation and reserves upgrade work");
        using var log = new PackagingRunLog(root, "timed");
        log.Track("x64", Create(full, batch: true));
        log.Track("arm64", Create(full with { Runtime = "win-arm64" }, batch: true));
        log.Report("[共享] [阶段] 准备共享依赖");
        Check(log.Estimate("x64") > 0 && log.Estimate("arm64") > 0, "shared markers advance both architectures");
        log.Report("[x64] [阶段] 生成安装包");
        Check(log.Estimate("x64") > log.Estimate("arm64"), "architecture markers advance only their own bar");
        var training = Create(full);
        training.Advance("编译主程序", At(1));
        training.Advance("编译升级程序", At(601));
        training.SaveVerified(At(671));
        double AtUpdater(bool batch)
        {
            var progress = Create(full, batch);
            progress.Advance("编译升级程序", At(10));
            return progress.Estimate(At(10));
        }
        Check(AtUpdater(false) > AtUpdater(true), "verified stage timings are reused only for matching runs");
        File.WriteAllText(Directory.GetFiles(directory, "*.json").Single(), "{bad data");
        Check(AtUpdater(false) < 25, "damaged timing cache falls back to default weights");
    }

    static async Task CheckManualBatchAsync(string root, CancellationToken token)
    {
        using (var buffered = new PackagingRunLog(root, "checks"))
        {
            buffered.Report("[共享] [阶段] 拉取源码");
            Check(buffered.Stage("arm64") == "拉取源码", "shared phase for both architectures");
            for (int i = 0; i < 2000; i++) buffered.Report("[x64] output " + i);
            buffered.Report("[arm64] [阶段] 编译主程序");
            buffered.Report("[x64] error token=secret-for-test");
            var preview = buffered.Snapshot("全部日志")!;
            Check(preview.Split('\n').Length == 1000 && buffered.Snapshot("全部日志") is null, "UI log is bounded and idle ticks do not redraw");
            Check(buffered.Stage("arm64") == "编译主程序" && !buffered.Snapshot("arm64", true)!.Contains("output "), "independent progress and filtering");
            Check(buffered.Snapshot("仅错误", true)!.Contains("error") && !preview.Contains("secret-for-test"), "filter and redact errors");
            buffered.Dispose();
            Check(File.ReadLines(buffered.FilePath).Count() == 2003 && !File.ReadAllText(buffered.FilePath).Contains("secret-for-test"),
                "complete local log is retained without credentials");
        }
        var scripts = Path.Combine(root, "batch scripts");
        var win = Path.Combine(scripts, "win-package");
        var source = Path.Combine(root, "source dir");
        var output = Path.Combine(root, "publish", "win-x64");
        Directory.CreateDirectory(win);
        Directory.CreateDirectory(source);
        var originals = Path.Combine(AppContext.BaseDirectory, "Scripts", "Desktop");
        foreach (var file in new[] { "publish-openclaw.ps1", "publish-root-config.ps1", "prepare-desktop-batch.ps1", "win-package/publish-upgrade-package-win-x64.ps1" })
            File.Copy(Path.Combine(originals, file), Path.Combine(scripts, file));
        await File.WriteAllTextAsync(Path.Combine(win, "publish-config.json"), JsonSerializer.Serialize(new { RootDirectory = output }), token);
        File.Copy(Path.Combine(originals, "win-package", "publish-config.ps1"), Path.Combine(win, "publish-config.ps1"));
        await File.WriteAllTextAsync(Path.Combine(win, "release-windows.ps1"), "function Assert-WindowsRelease {}", token);
        await File.WriteAllTextAsync(Path.Combine(scripts, "backup-staging-release.ps1"), "function Backup-StagingRelease {}", token);
        // 保留实际的发布渠道和目录校验，仅替换测试中的源码拉取。
        await File.AppendAllTextAsync(Path.Combine(scripts, "publish-root-config.ps1"), """

            function Confirm-DesktopOssHost($src,$rid,$address,$beta) {
                if ($beta) { throw 'unexpected beta' }
                Resolve-DesktopOssHost $rid $address $beta
            }
            function Sync-DesktopSource($SourceDirectory) {
                Add-Content (Join-Path $SourceDirectory 'runs') 'pull'
                if (Test-Path (Join-Path $SourceDirectory 'fail')) { throw 'pull failed' }
            }
            """, token);
        await File.AppendAllTextAsync(Path.Combine(scripts, "publish-openclaw.ps1"), """

            function Get-OpenClawApiToken { 'fixture' }
            function Get-OpenClawExecutable { 'fixture' }
            function Download-OpenClawArtifact($Url,$DestinationPath,$ApiToken,$CurlExecutable) {
                Add-Content (Join-Path $env:CLIENT_PUBLISH_SOURCE_DIRECTORY 'runs') ([IO.Path]::GetFileName($DestinationPath))
                Set-Content $DestinationPath 'fresh'
            }
            """, token);
        await File.WriteAllTextAsync(Path.Combine(win, "publish-win-x64.ps1"), """
            param($SourceDirectory,$RuntimeIdentifier,$PreparedArtifactDirectory,$RootDirectory,$PublishAot,$ArtifactEnvironment)
            $other = if ($RuntimeIdentifier -eq 'win-x64') {'win-arm64'} else {'win-x64'}
            if ((Split-Path $RootDirectory -Leaf) -ne $RuntimeIdentifier) { throw 'wrong root' }
            $archive = if ($ArtifactEnvironment -eq 'Production') { 'openclaw-master.tgz' } else { 'openclaw-release.tgz' }
            foreach ($name in $archive,'node_modules.7z') {
                if (!(Test-Path (Join-Path $PreparedArtifactDirectory $name))) { throw 'missing dependency' }
            }
            Set-Content (Join-Path $SourceDirectory $RuntimeIdentifier) $PreparedArtifactDirectory
            $deadline = [DateTime]::UtcNow.AddSeconds(10)
            while (!(Test-Path (Join-Path $SourceDirectory $other))) {
                if ([DateTime]::UtcNow -gt $deadline) {throw 'not parallel'}
                Start-Sleep -Milliseconds 40
            }
            if ($RuntimeIdentifier -eq 'win-arm64' -and (Test-Path (Join-Path $SourceDirectory 'cancel'))) {Start-Sleep -Seconds 30}
            if ($RuntimeIdentifier -eq 'win-arm64' -and (Test-Path (Join-Path $SourceDirectory 'arm-fail'))) {throw 'arm fixture failure'}
            """, token);
        await File.WriteAllTextAsync(Path.Combine(win, "upgrade-win-x64.ps1"), """
            param($RuntimeIdentifier,$RootDirectory,$CurrentVersion,$NextVersion,$OssHost,$BackupStagingRelease)
            if (!$OssHost.EndsWith('/' + $RuntimeIdentifier)) { throw 'wrong update URL' }
            Set-Content (Join-Path $env:CLIENT_PUBLISH_SOURCE_DIRECTORY "$RuntimeIdentifier-version") "$CurrentVersion/$NextVersion"
            [IO.File]::WriteAllText((Join-Path $env:CLIENT_PUBLISH_SOURCE_DIRECTORY "$RuntimeIdentifier-info"),
                ($env:CLIENT_PUBLISH_UPGRADE_TYPE + '|' + $env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION))
            """, token);
        var shell = PowerShellTaskRunner.ResolvePowerShell();
        PluginCommand Make(string rid, string current, bool production = false)
        {
            var request = new PluginRequest("windows-package", scripts, rid, current, "1.0.3", "", source, "upgrade", UseProductionArtifacts: production, Upgrade: SampleUpgrade());
            if (OperatingSystem.IsWindows()) return TaskCatalog.Get(request.Task).Prepare(request);
            var path = Path.Combine(win, "publish-upgrade-package-win-x64.ps1");
            var target = TaskCatalog.GetDesktopOutputRoot(request.Task, scripts, rid);
            return new PluginCommand(shell, ["-NoProfile", "-File", path, "-RuntimeIdentifier", rid, "-RootDirectory", target,
                "-SourceDirectory", source, "-CurrentVersion", current, "-NextVersion", request.NextVersion, "-PackageType", "upgrade",
                "-OssHost", "https://example.test/" + rid, "-ArtifactEnvironment", production ? "Production" : "Test"], win, target, path, source, production, Upgrade: request.Upgrade);
        }
        var x64 = Make("win-x64", "1.0.1");
        var arm64 = Make("win-arm64", "1.0.2");
        if (OperatingSystem.IsWindows())
        {
            var request = new PluginRequest("windows-package", scripts, "win-x64", "1.0.1", "1.0.3", "", source, "installer", Beta: true);
            var plugin = TaskCatalog.Get(request.Task);
            var beta = plugin.Prepare(request);
            Check(plugin.Prepare(request with { Upgrade = SampleUpgrade() }).Upgrade is null, "仅安装包时应忽略上次的升级信息");
            Check(beta.Beta && beta.Arguments.Contains("-Beta") && !x64.Arguments.Contains("-Beta"), "beta 参数仅传给测试版");
            Check(beta.OutputRoot == Path.Combine(root, "publish-Beta", "win-x64") &&
                beta.Arguments.SkipWhile(arg => arg != "-RootDirectory").Skip(1).First() == beta.OutputRoot,
                "beta 传给脚本的路径与界面展示的独立输出目录一致");
            var plan = DesktopReleasePlan.Create(beta, "win-x64", "1.0.1", "1.0.3", "installer");
            Check(!plan.HasUpdate, "仅生成 beta 安装包时不应生成差分包");
            var setup = Directory.CreateDirectory(Path.Combine(beta.OutputRoot, "output", "setup"));
            File.WriteAllText(Path.Combine(setup.FullName, "1.0.3-beta.exe"), "fixture");
            plan.Verify(new CollectingProgress());
            Directory.CreateDirectory(Path.Combine(beta.OutputRoot, "back_1.0.3"));
            Check(PackagingVersionReader.GetBetaVersions(beta.OutputRoot) == ("1.0.3", "1.0.4"), "beta 按自己的备份递增版本");
            var betaBaseline = Directory.CreateDirectory(Path.Combine(beta.OutputRoot, "OldRelease"));
            File.WriteAllText(Path.Combine(betaBaseline.FullName, "generalupdate.manifest.json"), """{"clientVersion":"1.0.3","channel":"beta"}""");
            foreach (var kind in new[] { "upgrade", "upgrade-installer" })
            {
                var combined = plugin.Prepare(request with { PackageType = kind, CurrentVersion = "1.0.3", NextVersion = "1.0.4", Upgrade = SampleUpgrade() });
                Check(combined.OutputRoot == beta.OutputRoot && combined.Arguments.Contains(WindowsPublishConfigStore.DefaultTestOssHost + "/win-x64"), "beta 应传递测试版的地址");
                Check(DesktopReleasePlan.Create(combined, "win-x64", "1.0.3", "1.0.4", kind).HasUpdate, "beta 应使用独立基线生成升级包");
            }
        }
        var fullOnly = DesktopReleasePlan.Create(x64, "win-x64", "1.0.0", "1.0.3", "upgrade");
        Check(fullOnly.FullOnly && fullOnly.HasUpdate, "新目录跨版本发布必须生成完整升级包");
        try { fullOnly.Verify(new CollectingProgress()); throw new Exception("缺少完整升级包时误报成功"); }
        catch (InvalidDataException) { }
        var firstPlan = DesktopReleasePlan.Create(x64, "win-x64", "1.0.3", "1.0.3", "upgrade");
        CheckPackagingProgress(firstPlan, root);
        try { firstPlan.Verify(new CollectingProgress()); throw new Exception("missing baseline was accepted"); }
        catch (InvalidDataException) { }
        var history = Directory.CreateDirectory(Path.Combine(output, "OutputPatchPackage"));
        File.WriteAllText(Path.Combine(history.FullName, "oss_config.json"), "[]");
        try { DesktopReleasePlan.Create(x64, "win-x64", "1.0.1", "1.0.3", "upgrade"); throw new Exception("lost baseline was treated as first publish"); }
        catch (InvalidOperationException) { }
        var baseline = Directory.CreateDirectory(Path.Combine(output, "OldRelease"));
        File.WriteAllText(Path.Combine(baseline.FullName, "generalupdate.manifest.json"), """{"clientVersion":"1.0.3"}""");
        Check(firstPlan.Verify(new CollectingProgress()).Contains("未生成差分包") &&
            PackagingVersionReader.GetLatestPatchVersions(output) == ("1.0.3", "1.0.4"), "first run reports baseline only and advances versions");
        try { DesktopReleasePlan.Create(x64, "win-x64", "1.0.1", "1.0.4", "upgrade"); throw new Exception("wrong baseline was accepted"); }
        catch (InvalidOperationException) { }
        var missingPatch = DesktopReleasePlan.Create(x64, "win-x64", "1.0.3", "1.0.4", "upgrade");
        var marker = Path.Combine(history.FullName, ".win-x64.upload.json");
        File.WriteAllText(marker, "{}");
        try { DesktopReleasePlan.Create(x64, "win-x64", "1.0.3", "1.0.4", "upgrade"); throw new Exception("pending upload allowed a new release"); }
        catch (InvalidOperationException ex) when (ex.Message.Contains("补传升级包")) { }
        File.Delete(marker);
        var installerMarker = Path.Combine(history.FullName, ".win-x64.installer.json");
        File.WriteAllText(installerMarker, "{}");
        try { DesktopReleasePlan.Create(x64, "win-x64", "1.0.3", "1.0.4", "upgrade-installer"); throw new Exception("unfinished installer was ignored"); }
        catch (InvalidOperationException ex) when (ex.Message.Contains("补做安装包")) { }
        File.Delete(installerMarker);
        try { missingPatch.Verify(new CollectingProgress()); throw new Exception("missing patch was accepted"); }
        catch (InvalidDataException) { }
        var runner = new PowerShellTaskRunner();
        var log = new CollectingProgress();
        var runs = Path.Combine(source, "runs");
        if (OperatingSystem.IsWindows())
        {
            var probe = Path.Combine(win, "日志测试.ps1");
            await File.WriteAllTextAsync(probe, """
                param($SourceDirectory)
                [Console]::OutputEncoding = [Text.Encoding]::GetEncoding(936)
                . (Join-Path $PSScriptRoot 'publish-config.ps1')
                Write-Host '[阶段] 准备共享依赖'
                Write-Output "输出目录：$SourceDirectory"
                [Console]::Error.WriteLine('错误：下载失败')
                throw '打包异常'
                """, new UTF8Encoding(true), token);
            var legacy = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "WindowsPowerShell", "v1.0", "powershell.exe");
            foreach (var executable in new[] { shell, legacy }.Distinct(StringComparer.OrdinalIgnoreCase).Where(File.Exists))
            {
                using var record = new PackagingRunLog(root, Path.GetFileNameWithoutExtension(executable));
                var code = await runner.RunProcessAsync(executable,
                    ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", probe, "-SourceDirectory", @"D:\安装 目录\发布"],
                    win, record, token, logPrefix: "x64");
                var ui = record.Snapshot("全部日志")!;
                record.Dispose();
                Check(code != 0 && record.Stage("x64") == "准备共享依赖" && ui.Contains(@"输出目录：D:\安装 目录\发布") &&
                    ui.Contains("错误：下载失败") && ui.Contains("打包异常") && !ui.Contains('\uFFFD') &&
                    File.ReadAllText(record.FilePath, new UTF8Encoding(false, true)) == ui + Environment.NewLine,
                    $"Windows script output, errors and saved UTF-8 log match for {executable}: {ui}");
            }
        }
        var result = await runner.RunDesktopBatchAsync(x64, arm64, false, false, log, token);
        Check(log.Text.Contains("[共享] [阶段] 准备共享依赖") && log.Text.Contains("[x64] [阶段] 检查版本和发布目录") &&
            log.Text.Contains("[arm64] [阶段] 检查版本和发布目录") && !log.Text.Contains('\uFFFD'),
            "shared preparation and both architecture logs preserve Chinese: " + log.Text);
        Check(result == (0, 0) && File.ReadAllLines(runs).SequenceEqual(["pull", "openclaw-release.tgz", "node_modules.7z"]),
            "one pull and two shared downloads, concurrent architecture workers: " + log.Text);
        string Read(string file) => File.ReadAllText(Path.Combine(source, file)).Trim();
        Check(Read("win-x64-info") == "optional|" + SampleUpgrade().Description && Read("win-arm64-info") == Read("win-x64-info"),
            "并行打包的两个子进程都应收到升级类型和多行简介");
        Check(Read("win-x64") == Path.Combine(root, "publish", "OpenClaw") &&
            Read("win-x64") == Read("win-arm64") && Read("win-x64-version") == "1.0.1/1.0.3" &&
            Read("win-arm64-version") == "1.0.2/1.0.3", "shared cache and independent versions");
        File.Delete(runs);
        result = await runner.RunDesktopBatchAsync(x64, arm64, false, true, log, token);
        Check(result == (0, 0) && File.ReadAllLines(runs).SequenceEqual(["pull", "node_modules.7z"]), "only explicitly refreshed archive downloads");
        File.Delete(runs);
        var prodX64 = Make("win-x64", "1.0.1", true);
        var prodArm = Make("win-arm64", "1.0.2", true);
        try { await runner.RunDesktopBatchAsync(prodX64, arm64, false, false, log, token); throw new Exception("mixed environments were accepted"); }
        catch (ArgumentException) { }
        result = await runner.RunDesktopBatchAsync(prodX64, prodArm, false, false, log, token);
        Check(result == (0, 0) && File.ReadAllLines(runs).SequenceEqual(["pull", "openclaw-master.tgz", "node_modules.7z"]) &&
            Read("win-x64") == Path.Combine(root, "publish", "OpenClaw", "Production") && Read("win-x64") == Read("win-arm64"),
            "production uses its own downloads once for both architectures: " + log.Text);
        File.Delete(runs);
        await File.WriteAllTextAsync(Path.Combine(source, "arm-fail"), "", token);
        result = await runner.RunDesktopBatchAsync(x64, arm64, false, false, log, token);
        Check(result.X64 == 0 && result.Arm64 != 0 && File.ReadAllLines(runs).SequenceEqual(["pull"]),
            "failure stays isolated and caches survive");
        File.Delete(Path.Combine(source, "arm-fail"));
        File.Delete(Path.Combine(source, "win-x64"));
        File.Delete(Path.Combine(source, "win-arm64"));
        await File.WriteAllTextAsync(Path.Combine(source, "cancel"), "", token);
        using (var stop = CancellationTokenSource.CreateLinkedTokenSource(token))
        {
            var completed = new ConcurrentQueue<(string, int)>();
            var pending = runner.RunDesktopBatchAsync(x64, arm64, false, false, log, stop.Token,
                onCompleted: (arch, exit) => completed.Enqueue((arch, exit)));
            while (!pending.IsCompleted && completed.IsEmpty) await Task.Delay(40, token);
            stop.Cancel();
            try { await pending.WaitAsync(TimeSpan.FromSeconds(8), token); throw new Exception("batch ignored cancellation"); }
            catch (OperationCanceledException) when (stop.IsCancellationRequested) { }
            Check(completed.SequenceEqual([("x64", 0)]), "completed x64 results survive cancellation of arm64");
        }
        File.Delete(Path.Combine(source, "cancel"));
        File.Delete(Path.Combine(source, "win-x64"));
        File.Delete(Path.Combine(source, "win-arm64"));
        await File.WriteAllTextAsync(Path.Combine(source, "fail"), "", token);
        try { await runner.RunDesktopBatchAsync(x64, arm64, false, false, log, token); throw new Exception("failed pull was ignored"); }
        catch (InvalidOperationException ex) when (ex.Message.Contains("共享准备失败")) { }
        Check(!File.Exists(Path.Combine(source, "win-x64")) && !File.Exists(Path.Combine(source, "win-arm64")), "failed pull blocks both workers");
        Console.WriteLine("Manual batch checks passed.");
    }

    static async Task CheckPackagingVersionDefaultsAsync(string root)
    {
        var configPath = WindowsPublishConfigStore.ConfigPath;
        var originalConfig = File.Exists(configPath) ? await File.ReadAllBytesAsync(configPath) : null;
        var outputRoot = Path.Combine(root, "manual-version-defaults");
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(configPath)!);
            await File.WriteAllTextAsync(configPath, JsonSerializer.Serialize(new
            {
                RootDirectory = outputRoot, LinuxRootDirectory = outputRoot, MacOSRootDirectory = outputRoot
            }));
            async Task CheckVersionsAsync(string current, string next, string description)
            {
                var viewModel = new MainViewModel();
                try
                {
                    Check(viewModel.Arm64.CurrentVersion == "1.0.0" && viewModel.Arm64.NextVersion == "1.0.0",
                        "arm64 without history uses the initial version pair independently of x64");
                    viewModel.SelectedArchitecture = "x64";
                    Check(viewModel.CurrentVersion == current && viewModel.NextVersion == next, description);
                }
                finally { await viewModel.CloseAsync(); }
            }
            var runtime = TaskCatalog.Host switch
            {
                NativeHost.Windows => "win-x64", NativeHost.MacOS => "osx-x64", _ => "linux-x64"
            };
            var patchDirectory = Path.Combine(TaskCatalog.Host == NativeHost.Windows ? outputRoot : Path.Combine(outputRoot, runtime), "OutputPatchPackage");
            await CheckVersionsAsync("1.0.0", "1.0.0", "manual packaging defaults when patch directory is missing");
            Directory.CreateDirectory(patchDirectory);
            await CheckVersionsAsync("1.0.0", "1.0.0", "manual packaging defaults when patch directory is empty");
            await File.WriteAllTextAsync(Path.Combine(patchDirectory, "unrecognized.zip"), "");
            await CheckVersionsAsync("1.0.0", "1.0.0", "manual packaging defaults when no filename contains a version");
            var stableRoot = Directory.GetParent(patchDirectory)!.FullName;
            var output = Directory.CreateDirectory(Path.Combine(stableRoot, "output")).FullName;
            string Installer(string version) => TaskCatalog.Host switch
            {
                NativeHost.Windows => Path.Combine(Directory.CreateDirectory(Path.Combine(output, "setup")).FullName, version + ".exe"),
                NativeHost.MacOS => Path.Combine(output, $"WarrenqF1-{version}-osx-x64.dmg"),
                _ => Path.Combine(output, $"warrenqf1_{version}_amd64.deb")
            };
            Directory.CreateDirectory(Path.Combine(stableRoot, "back_1.0.0"));
            await File.WriteAllTextAsync(Installer("1.0.0"), "");
            await File.WriteAllTextAsync(Installer("9.9.9-beta"), "wrong channel");
            if (TaskCatalog.Host == NativeHost.MacOS)
            {
                await File.WriteAllTextAsync(Path.Combine(output, "WarrenqF1-beta-9.9.9-osx-x64.dmg"), "beta");
                await File.WriteAllTextAsync(Path.Combine(output, "WarrenqF1-9.9.9-osx-arm64.dmg"), "other architecture");
            }
            await CheckVersionsAsync("1.0.0", "1.0.0", "backups, empty and unrelated installers do not advance versions");
            await File.WriteAllTextAsync(Installer("1.0.0"), "first installer");
            await CheckVersionsAsync("1.0.0", "1.0.1", "first installer advances the next version without a patch");
            await File.WriteAllTextAsync(Installer("1.0.10"), "newer installer");
            await File.WriteAllTextAsync(Installer("1.0.9"), "older installer");
            await CheckVersionsAsync("1.0.10", "1.0.11", "installer versions are compared numerically");
            await File.WriteAllTextAsync(Path.Combine(patchDirectory, TaskCatalog.Host == NativeHost.MacOS
                ? "app_v1.0.98_to_v1.0.99.dmg" : "patch_v1.0.98_to_v1.0.99.zip"), "");
            await CheckVersionsAsync("1.0.99", "1.1.0", "manual packaging preserves historical version reading and carry");
            var betaRoot = TaskCatalog.GetBetaRoot(stableRoot, runtime);
            var betaPatches = Directory.CreateDirectory(Path.Combine(betaRoot, "OutputPatchPackage")).FullName;
            await File.WriteAllTextAsync(Path.Combine(betaPatches, $".{runtime}.upload.json"), """{"Beta":true}""");
            var restarted = new MainViewModel();
            try
            {
                restarted.X64.Selected = false;
                Check(restarted.X64.CurrentVersion == "1.0.0" && restarted.X64.NextVersion == "1.0.0",
                    "beta without history uses the initial version pair");
                Check(restarted.IsBeta && restarted.X64.OutputPath == betaRoot && restarted.X64.UploadPending &&
                    restarted.X64.ShowProgress && restarted.X64.PendingAction == "补传升级包", "startup reveals beta upload without architecture selection");
                restarted.IsBeta = false;
                Check(!restarted.X64.HasPendingTask && restarted.HasOtherPending, "stable shows beta reminder without mixing roots");
                restarted.ShowOtherPendingCommand.Execute(null);
                Check(restarted.IsBeta && restarted.X64.UploadPending, "reminder opens original channel");
            }
            finally { await restarted.CloseAsync(); }
            await File.WriteAllTextAsync(Path.Combine(patchDirectory, $".{runtime}.installer.json"), "{}");
            var both = new MainViewModel();
            try
            {
                Check(!both.IsBeta && both.X64.InstallerPending && both.HasOtherPending, "both channels retain separate pending tasks");
                both.ShowOtherPendingCommand.Execute(null);
                Check(both.IsBeta && both.X64.UploadPending && both.HasOtherPending && !both.X64.InstallerPending, "beta retry does not use stable installer");
            }
            finally { await both.CloseAsync(); }
        }
        finally
        {
            if (originalConfig is not null) await File.WriteAllBytesAsync(configPath, originalConfig);
            else File.Delete(configPath);
        }
        Console.WriteLine("Manual packaging default version checks passed.");
    }

    static async Task CheckAgentExecutionFlowAsync(FakeModel model, string root, string keyName, CancellationToken token)
    {
        var profile = new AgentProfile { WorkspaceRoot = root, Files = true };
        using var workspace = new HarnessWorkspace(new HarnessSettings(model.Endpoint, "fake-model", keyName, root, profile), _ => { });
        await workspace.InitializeAsync(token);

        model.EnqueueText("我会先准备，然后创建文件。");
        model.EnqueueTool("write_workspace_file", new { path = "executed.txt", content = "从工具真正写入" }, "我现在会创建文件。");
        var visible = new StringBuilder();
        var pending = await workspace.SendAsync("直接创建文件 executed.txt", text => visible.Append(text), token);
        var approval = pending.Approvals.Single();
        var path = Path.Combine(root, "executed.txt");
        Check(pending.Text.Length == 0 && visible.Length == 0 && !File.Exists(path) && model.Requests.Count == 2,
            "a plan-only answer gets one execution retry and tool preambles do not enter the reply");
        using (var request = JsonDocument.Parse(model.Requests.Last()))
        {
            var messages = request.RootElement.GetProperty("messages").EnumerateArray().ToArray();
            Check(messages.Count(message => message.GetProperty("role").GetString() == "user" &&
                message.GetProperty("content").ToString().Contains("executed.txt")) == 1,
                "the execution retry reuses the user's request without duplicating it");
        }

        model.EnqueueText("已创建 executed.txt。");
        var completed = await workspace.DecideAsync(approval.Id, true, text => visible.Append(text), token);
        Check(completed.Approvals.Count == 0 && visible.ToString() == "已创建 executed.txt。" &&
            await File.ReadAllTextAsync(path, token) == "从工具真正写入",
            "approval executes a real write and shows only the confirmed result");

        var requests = model.Requests.Count;
        model.EnqueueText("SHA-256 可以校验文件内容是否变化。");
        var answer = await workspace.SendAsync("SHA-256 有什么作用？", cancellationToken: token);
        Check(answer.Text.StartsWith("SHA-256") && model.Requests.Count == requests + 1, "a normal answer uses one request");

        requests = model.Requests.Count;
        model.EnqueueText("我可以创建文件，请提供文件名和内容？");
        var question = await workspace.SendAsync("创建一个文件", cancellationToken: token);
        Check(question.Text.EndsWith('？') && model.Requests.Count == requests + 1,
            "a clarification is displayed once without an execution retry");

        requests = model.Requests.Count;
        model.EnqueueText("我会创建文件。");
        model.EnqueueText("我将开始写入。");
        var stalled = await workspace.SendAsync("直接创建另一个文件", cancellationToken: token);
        Check(stalled.Text.Length == 0 && stalled.Notice?.Contains("操作尚未执行") == true &&
            model.Requests.Count == requests + 2, "repeated promises stop after one retry and report no execution");

        await workspace.SetModeAsync("plan", token);
        requests = model.Requests.Count;
        model.EnqueueText("我会先确认要创建的目录。");
        var plan = await workspace.SendAsync("直接创建一个文件", cancellationToken: token);
        Check(plan.Text.StartsWith("我会") && plan.Approvals.Count == 0 && model.Requests.Count == requests + 1,
            "planning mode never retries a reply as an execution request");

        using var chatOnly = new HarnessWorkspace(
            new HarnessSettings(model.Endpoint, "fake-model", keyName, root, profile with { Files = false }), _ => { });
        await chatOnly.InitializeAsync(token);
        requests = model.Requests.Count;
        model.EnqueueText("我会创建文件。");
        var disabled = await chatOnly.SendAsync("直接创建文件 disabled.txt", cancellationToken: token);
        Check(disabled.Text.Length == 0 && disabled.Notice?.Contains("未启用执行工具") == true &&
            model.Requests.Count == requests + 1 && !File.Exists(Path.Combine(root, "disabled.txt")),
            "missing permissions produce a concrete blocker without another model request");
        Console.WriteLine("Agent execution and concise reply checks passed.");
    }

    static async Task CheckAgentLatestPackagingAsync(FakeModel model, string root, string keyName, CancellationToken token)
    {
        if (!OperatingSystem.IsWindows()) throw new PlatformNotSupportedException("This fixture exercises the Windows desktop plugin.");
        var scripts = Path.Combine(root, "agent-desktop");
        var win = Path.Combine(scripts, "win-package");
        var source = Path.Combine(root, "agent-source");
        var outputRoot = Path.Combine(root, "agent-output", "win-x64");
        var sharedCache = Path.Combine(root, "agent-output", "OpenClaw");
        Directory.CreateDirectory(win);
        Directory.CreateDirectory(source);
        await File.WriteAllTextAsync(Path.Combine(scripts, "publish-upgrade-archive.ps1"), "", token);
        await File.WriteAllTextAsync(Path.Combine(scripts, "publish-root-config.ps1"), "", token);
        await File.WriteAllTextAsync(Path.Combine(scripts, "publish-openclaw.ps1"), "", token);
        await File.WriteAllTextAsync(Path.Combine(win, "publish-config.json"), JsonSerializer.Serialize(new { RootDirectory = outputRoot, OssHost = "https://prod.test/updates", TestOssHost = "https://example.test/updates" }), token);
        var resultFile = Path.Combine(source, "executed.json");
        await File.WriteAllTextAsync(Path.Combine(win, "publish-upgrade-package-win-x64.ps1"),
            "param($CurrentVersion,$NextVersion,$SourceDirectory,$RuntimeIdentifier,$PackageType,$PublishAot,$OssHost,$RefreshOpenClaw,$RefreshNodeModules,$ArtifactEnvironment='Test',$RootDirectory,[switch]$Beta)\n" +
            "if (Test-Path -LiteralPath (Join-Path $SourceDirectory 'diagnostic-failure')) { Write-Output ('x' * 20000); [Console]::Error.WriteLine((Get-Content -Raw -LiteralPath (Join-Path $SourceDirectory 'diagnostic-failure'))); exit 7 }\n" +
            "@{ upgradeType=$env:CLIENT_PUBLISH_UPGRADE_TYPE; description=$env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION; current=$CurrentVersion; next=$NextVersion; source=$SourceDirectory; runtime=$RuntimeIdentifier; package=$PackageType; aot=$PublishAot; host=$OssHost; openclaw=$RefreshOpenClaw; node=$RefreshNodeModules; environment=$ArtifactEnvironment; root=$RootDirectory; beta=$Beta.IsPresent; pathFirst=($env:PATH -split [IO.Path]::PathSeparator)[0] } | ConvertTo-Json | Set-Content -Encoding UTF8 -LiteralPath (Join-Path $SourceDirectory 'executed.json')\n", token);
        var logs = new ConcurrentQueue<string>();
        var profile = new AgentProfile { Name = "Packaging skill", Endpoint = model.Endpoint, Model = "fake-model", KeyEnvironmentVariable = keyName,
            WorkspaceRoot = root, ScriptsDirectory = scripts, Packaging = true };
        var options = new DesktopPackagingOptions("x64", false, "", "", Upgrade: SampleUpgrade());
        using var workspace = new HarnessWorkspace(new HarnessSettings(profile.Endpoint, profile.Model, keyName, scripts, profile), logs.Enqueue, () => source, () => scripts, () => options);
        await workspace.InitializeAsync(token);

        model.EnqueueTool("publish_latest_desktop_packages", new { });
        var approval = (await workspace.SendAsync("发布最新安装包+升级包", cancellationToken: token)).Approvals.Single();
        Check(approval.Details.Contains("当前版本：1.0.0") && approval.Details.Contains("下次版本：1.0.1") &&
            approval.Details.Contains("测试环境 · Test_local") && approval.Details.Contains("OpenClaw：使用缓存") && approval.Details.Contains("node_modules：使用缓存") &&
            approval.Details.Contains("Native AOT：关闭") && approval.Details.Contains("https://prod.test/updates/win-x64") &&
            approval.Details.Contains("https://repo.gildata.com:443/artifactory/Release_local/WarrenqF1/Updates/win-x64/yyyyMM.dd.NNN/") && approval.Details.Contains(sharedCache),
            "skill shows the upload destination, shared configuration, initial versions and cached artifacts by default");
        Check(approval.Details.Contains(SampleUpgrade().Type) && approval.Details.Contains("小Q 支持批量上传研报。"),
            "审批应展示升级类型和简介");
        Check(!File.Exists(resultFile), "skill does not execute before approval");
        Check(model.Requests.Last().Contains("publish_latest_desktop_packages"), "built-in skill is exposed to the model");
        model.EnqueueText("done");
        await workspace.DecideAsync(approval.Id, true, cancellationToken: token);
        Check(logs.Any(s => s.Contains(sharedCache)), "local log identifies the actual artifact cache directory");
        using (var result = JsonDocument.Parse(await File.ReadAllTextAsync(resultFile, token)))
        {
            Check(result.RootElement.GetProperty("current").GetString() == "1.0.0" && result.RootElement.GetProperty("next").GetString() == "1.0.1" &&
                result.RootElement.GetProperty("runtime").GetString() == "win-x64" && result.RootElement.GetProperty("package").GetString() == "upgrade-installer" &&
                result.RootElement.GetProperty("source").GetString() == source && result.RootElement.GetProperty("openclaw").GetString() == "false" &&
                result.RootElement.GetProperty("node").GetString() == "false" && result.RootElement.GetProperty("aot").GetString() == "false" &&
                result.RootElement.GetProperty("host").GetString() == "https://prod.test/updates/win-x64", "approved skill passes shared settings and default download choices");
            Check(result.RootElement.GetProperty("upgradeType").GetString() == "optional" &&
                result.RootElement.GetProperty("description").GetString() == SampleUpgrade().Description,
                "Agent 打包子进程应保留中文、引号、换行和特殊字符");
            Check(result.RootElement.GetProperty("pathFirst").GetString() == (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator)[0],
                "agent inherits the same PATH as manual packaging");
        }

        var betaRoot = Path.Combine(root, "agent-output-Beta", "win-x64");
        Directory.CreateDirectory(Path.Combine(betaRoot, "back_2.3.4"));
        options = options with { Beta = true, UseProductionArtifacts = true };
        model.EnqueueTool("publish_latest_desktop_packages", new { });
        approval = (await workspace.SendAsync("发布测试版", cancellationToken: token)).Approvals.Single();
        Check(approval.Details.Contains(betaRoot) && approval.Details.Contains("当前版本：2.3.4") &&
            approval.Details.Contains("https://repo.gildata.com:443/artifactory/Release_local/WarrenqF1/Updates-Beta/win-x64/yyyyMM.dd.NNN/") &&
            !approval.Details.Contains("Release_local/WarrenqF1/Updates/") && approval.Details.Contains("https://example.test/updates/win-x64"),
            "agent uses the beta channel's folder, version and upload target");
        model.EnqueueText("done");
        await workspace.DecideAsync(approval.Id, true, cancellationToken: token);
        using (var result = JsonDocument.Parse(await File.ReadAllTextAsync(resultFile, token)))
            Check(result.RootElement.GetProperty("root").GetString() == betaRoot && result.RootElement.GetProperty("beta").GetBoolean() &&
                result.RootElement.GetProperty("host").GetString() == "https://example.test/updates/win-x64" &&
                result.RootElement.GetProperty("environment").GetString() == "Production",
                "approved beta request passes the selected output path to PowerShell");
        options = options with { Beta = false, UseProductionArtifacts = false };

        model.EnqueueTool("publish_latest_desktop_packages", new { });
        approval = (await workspace.SendAsync("发布", cancellationToken: token)).Approvals.Single();
        var beforeAotChange = await File.ReadAllTextAsync(resultFile, token);
        options = options with { PublishAot = true };
        model.EnqueueText("not executed");
        await workspace.DecideAsync(approval.Id, true, cancellationToken: token);
        Check(await File.ReadAllTextAsync(resultFile, token) == beforeAotChange && logs.Any(s => s.Contains("changed after approval")),
            "changing the manual AOT option after approval blocks stale execution");

        model.EnqueueTool("publish_latest_desktop_packages", new { });
        approval = (await workspace.SendAsync("发布", cancellationToken: token)).Approvals.Single();
        options = options with { Upgrade = new("可选升级", "审批后更改的简介") };
        model.EnqueueText("not executed");
        await workspace.DecideAsync(approval.Id, true, cancellationToken: token);
        Check(await File.ReadAllTextAsync(resultFile, token) == beforeAotChange, "审批后更改简介必须重新确认");
        options = options with { UseProductionArtifacts = true, Upgrade = SampleUpgrade() };
        foreach (var choice in new[] { (Open: true, Node: false), (Open: false, Node: true), (Open: true, Node: true) })
        {
            model.EnqueueTool("publish_latest_desktop_packages", new { downloadOpenClaw = choice.Open, downloadNodeModules = choice.Node });
            approval = (await workspace.SendAsync("发布并按要求下载制品", cancellationToken: token)).Approvals.Single();
            Check(approval.Details.Contains("生产环境 · Release_local") && approval.Details.Contains(Path.Combine(sharedCache, "Production")) &&
                approval.Details.Contains("OpenClaw：" + (choice.Open ? "重新下载" : "使用缓存")) &&
                approval.Details.Contains("node_modules：" + (choice.Node ? "重新下载" : "使用缓存")), "approval displays independent download choices");
            model.EnqueueText("done");
            await workspace.DecideAsync(approval.Id, true, cancellationToken: token);
            using var result = JsonDocument.Parse(await File.ReadAllTextAsync(resultFile, token));
            Check(result.RootElement.GetProperty("environment").GetString() == "Production" &&
                result.RootElement.GetProperty("aot").GetString() == "true" && result.RootElement.GetProperty("openclaw").GetString() == choice.Open.ToString().ToLowerInvariant() &&
                result.RootElement.GetProperty("node").GetString() == choice.Node.ToString().ToLowerInvariant(), "explicit independent download choices reach the script");
        }

        model.EnqueueTool("publish_latest_desktop_packages", new { });
        approval = (await workspace.SendAsync("发布", cancellationToken: token)).Approvals.Single();
        var beforePolicyChange = await File.ReadAllTextAsync(resultFile, token);
        await File.WriteAllTextAsync(Path.Combine(scripts, "publish-openclaw.ps1"), "changed", token);
        model.EnqueueText("not executed");
        await workspace.DecideAsync(approval.Id, true, cancellationToken: token);
        Check(await File.ReadAllTextAsync(resultFile, token) == beforePolicyChange && logs.Any(s => s.Contains("changed after approval")),
            "changed download policy invalidates approval");

        var patchDirectory = Path.Combine(outputRoot, "OutputPatchPackage");
        Directory.CreateDirectory(patchDirectory);
        await File.WriteAllTextAsync(Path.Combine(patchDirectory, "patch_v1.0.98_to_v1.0.99.zip"), "", token);
        model.EnqueueTool("publish_latest_desktop_packages", new { nextVersion = "1.2.3", architecture = "x64" });
        approval = (await workspace.SendAsync("发布最新安装包+升级包，下次版本 1.2.3", cancellationToken: token)).Approvals.Single();
        Check(approval.Details.Contains("当前版本：1.0.99") && approval.Details.Contains("下次版本：1.2.3"), "explicit next version overrides automatic increment");
        model.EnqueueText("done");
        await workspace.DecideAsync(approval.Id, true, cancellationToken: token);
        using (var result = JsonDocument.Parse(await File.ReadAllTextAsync(resultFile, token)))
            Check(result.RootElement.GetProperty("current").GetString() == "1.0.99" && result.RootElement.GetProperty("next").GetString() == "1.2.3", "explicit version reaches the script");

        model.EnqueueTool("publish_latest_desktop_packages", new { nextVersion = "", architecture = "" });
        approval = (await workspace.SendAsync("发布最新安装包+升级包", cancellationToken: token)).Approvals.Single();
        Check(approval.Details.Contains("当前版本：1.0.99") && approval.Details.Contains("下次版本：1.1.0"), "automatic version carries at 100");
        var priorResult = await File.ReadAllTextAsync(resultFile, token);
        var newer = Path.Combine(patchDirectory, "patch_v1.0.99_to_v1.1.0.zip");
        await File.WriteAllTextAsync(newer, "", token);
        File.SetLastWriteTimeUtc(newer, DateTime.UtcNow.AddSeconds(5));
        model.EnqueueText("not executed");
        await workspace.DecideAsync(approval.Id, true, cancellationToken: token);
        Check(await File.ReadAllTextAsync(resultFile, token) == priorResult && logs.Any(s => s.Contains("changed after approval")),
            "changed patch history invalidates approval instead of running with stale versions");
        foreach (var invalid in new[] { (Next: "1.1.0", Architecture: "x64", Error: "必须大于"),
            (Next: "1.2.100", Architecture: "x64", Error: "0 到 99"),
            (Next: "1.2.0", Architecture: "x86", Error: "CPU 架构"),
            (Next: "1.2.0", Architecture: "mips,x64", Error: "CPU 架构") })
        {
            using var invalidWorkspace = new HarnessWorkspace(new HarnessSettings(profile.Endpoint, profile.Model, keyName, scripts, profile), logs.Enqueue, () => source, () => scripts, () => options);
            await invalidWorkspace.InitializeAsync(token);
            model.EnqueueTool("publish_latest_desktop_packages", new { nextVersion = invalid.Next, architecture = invalid.Architecture });
            try
            {
                await invalidWorkspace.SendAsync("发布安装包和升级包", cancellationToken: token);
                throw new Exception("FAIL: invalid packaging target accepted");
            }
            catch (Exception ex) when (ex is ArgumentException or PlatformNotSupportedException)
            {
                Check(ex.Message.Contains(invalid.Error), "invalid target reports a specific error");
            }
        }
        Check(await File.ReadAllTextAsync(resultFile, token) == priorResult, "invalid targets never start a package script");
        await File.WriteAllTextAsync(Path.Combine(source, "diagnostic-failure"), "fatal: unable to access PRIVATE_DIAGNOSTIC_SECRET", token);
        model.EnqueueTool("publish_latest_desktop_packages", new { nextVersion = "1.2.0" });
        approval = (await workspace.SendAsync("发布", cancellationToken: token)).Approvals.Single();
        model.EnqueueText("failed");
        await workspace.DecideAsync(approval.Id, true, cancellationToken: token);
        Check(logs.Any(line => line.Contains("PRIVATE_DIAGNOSTIC_SECRET")), "complete error stays available in local task output");
        Check(model.Requests.Last().Contains("Git source synchronization failed") && model.Requests.Last().Contains("last 8192 characters") &&
            !model.Requests.Last().Contains("PRIVATE_DIAGNOSTIC_SECRET"), "failure returns classified tail without sending raw logs to model");
        model.EnqueueTool("read_last_packaging_failure", new { });
        model.EnqueueText("diagnosed");
        await workspace.SendAsync("查找刚才失败的原因", cancellationToken: token);
        Check(model.Requests.Last().Contains("Git source synchronization failed") && !model.Requests.Last().Contains("PRIVATE_DIAGNOSTIC_SECRET"),
            "subsequent diagnosis uses retained classification without exposing the raw log");
        await File.WriteAllTextAsync(Path.Combine(source, "diagnostic-failure"), "curl: (22) The requested URL returned error: 404\n下载制品失败：PRIVATE_DIAGNOSTIC_SECRET", token);
        model.EnqueueTool("publish_latest_desktop_packages", new { nextVersion = "1.2.0" });
        approval = (await workspace.SendAsync("发布", cancellationToken: token)).Approvals.Single();
        model.EnqueueText("failed");
        await workspace.DecideAsync(approval.Id, true, cancellationToken: token);
        Check(model.Requests.Last().Contains("An artifact download failed") && !model.Requests.Last().Contains("The artifact download received HTTP 403") &&
            !model.Requests.Last().Contains("PRIVATE_DIAGNOSTIC_SECRET"), "non-403 download failure is not misclassified or disclosed");
        await File.WriteAllTextAsync(Path.Combine(source, "diagnostic-failure"),
            "缓存不存在，将下载制品：PRIVATE_DIAGNOSTIC_SECRET/openclaw-release.tgz\ncurl: (22) The requested URL returned error: 403\n下载制品失败：PRIVATE_DIAGNOSTIC_SECRET", token);
        model.EnqueueTool("publish_latest_desktop_packages", new { nextVersion = "1.2.0" });
        approval = (await workspace.SendAsync("发布", cancellationToken: token)).Approvals.Single();
        model.EnqueueText("failed");
        await workspace.DecideAsync(approval.Id, true, cancellationToken: token);
        Check(model.Requests.Last().Contains("The artifact download received HTTP 403") && model.Requests.Last().Contains("The OpenClaw archive was absent") &&
            !model.Requests.Last().Contains("PRIVATE_DIAGNOSTIC_SECRET"), "403 and missing cache produce precise signals without raw paths or secrets");
        model.EnqueueTool("read_last_packaging_failure", new { });
        model.EnqueueText("diagnosed");
        await workspace.SendAsync("排查刚才失败的原因", cancellationToken: token);
        Check(model.Requests.Last().Contains("The artifact download received HTTP 403") && !model.Requests.Last().Contains("PRIVATE_DIAGNOSTIC_SECRET"),
            "subsequent diagnosis retains the 403 classification without raw output");
        await File.WriteAllTextAsync(Path.Combine(source, "diagnostic-failure"),
            "Error: HTTPClientError.connectTimeout\nApple 公证提交失败（退出代码：1）：macOS DMG PRIVATE_DIAGNOSTIC_SECRET", token);
        model.EnqueueTool("publish_latest_desktop_packages", new { nextVersion = "1.2.0" });
        approval = (await workspace.SendAsync("发布", cancellationToken: token)).Approvals.Single();
        model.EnqueueText("failed");
        await workspace.DecideAsync(approval.Id, true, cancellationToken: token);
        Check(model.Requests.Last().Contains("Apple notarization reported a connection timeout") &&
            model.Requests.Last().Contains("Submission status is unknown") && !model.Requests.Last().Contains("PRIVATE_DIAGNOSTIC_SECRET"),
            "notarization timeout is classified without exposing raw output or assuming submission status");
        await workspace.ResetAsync(token);
        await File.WriteAllTextAsync(Path.Combine(source, "diagnostic-failure"),
            "Apple 公证提交失败（退出代码：1）：macOS DMG PRIVATE_DIAGNOSTIC_SECRET", token);
        model.EnqueueTool("publish_latest_desktop_packages", new { nextVersion = "1.2.0" });
        approval = (await workspace.SendAsync("发布", cancellationToken: token)).Approvals.Single();
        model.EnqueueText("failed");
        await workspace.DecideAsync(approval.Id, true, cancellationToken: token);
        Check(model.Requests.Last().Contains("macOS notarization reported an error") &&
            !model.Requests.Last().Contains("connection timeout") && !model.Requests.Last().Contains("PRIVATE_DIAGNOSTIC_SECRET"),
            "other notarization failures are not classified as timeouts or disclosed");
        await workspace.ResetAsync(token);
        await File.WriteAllTextAsync(Path.Combine(source, "diagnostic-failure"),
            "Apple 公证连接超时：macOS DMG PRIVATE_DIAGNOSTIC_SECRET", token);
        model.EnqueueTool("publish_latest_desktop_packages", new { nextVersion = "1.2.0" });
        approval = (await workspace.SendAsync("发布", cancellationToken: token)).Approvals.Single();
        model.EnqueueText("failed");
        await workspace.DecideAsync(approval.Id, true, cancellationToken: token);
        Check(model.Requests.Last().Contains("Apple notarization reported a connection timeout") &&
            !model.Requests.Last().Contains("PRIVATE_DIAGNOSTIC_SECRET"), "new timeout message is classified without exposing raw output");
        await File.WriteAllTextAsync(Path.Combine(source, "diagnostic-failure"), "unrecognized PRIVATE_DIAGNOSTIC_SECRET", token);
        model.EnqueueTool("publish_latest_desktop_packages", new { nextVersion = "1.2.0" });
        approval = (await workspace.SendAsync("发布", cancellationToken: token)).Approvals.Single();
        model.EnqueueText("failed");
        await workspace.DecideAsync(approval.Id, true, cancellationToken: token);
        Check(model.Requests.Last().Contains("No recognized error signal was found") && !model.Requests.Last().Contains("PRIVATE_DIAGNOSTIC_SECRET"),
            "unknown failure asks for a redacted local error instead of inventing a cause");
        await workspace.ResetAsync(token);
        model.EnqueueTool("read_last_packaging_failure", new { });
        model.EnqueueText("no diagnosis");
        await workspace.SendAsync("查找刚才失败的原因", cancellationToken: token);
        Check(model.Requests.Last().Contains("No packaging failure diagnostic is available"), "reset clears the previous session diagnostic");
        File.Delete(Path.Combine(source, "diagnostic-failure"));
        Console.WriteLine("Agent latest desktop packaging skill checks passed.");
    }

    static async Task CheckAgentMultiPackagingAsync(FakeModel model, string root, string keyName, CancellationToken token)
    {
        if (!OperatingSystem.IsLinux()) throw new PlatformNotSupportedException("This fixture exercises the Linux desktop plugin.");
        var scripts = Path.Combine(root, "agent-multi-desktop");
        var linux = Path.Combine(scripts, "linux-package");
        var win = Path.Combine(scripts, "win-package");
        var source = Path.Combine(root, "agent-multi-source");
        var outputRoot = Path.Combine(root, "agent-multi-output");
        Directory.CreateDirectory(linux);
        Directory.CreateDirectory(win);
        Directory.CreateDirectory(source);
        await File.WriteAllTextAsync(Path.Combine(scripts, "publish-root-config.ps1"), "", token);
        await File.WriteAllTextAsync(Path.Combine(scripts, "publish-openclaw.ps1"), "", token);
        await File.WriteAllTextAsync(Path.Combine(win, "publish-config.json"), JsonSerializer.Serialize(new { LinuxRootDirectory = outputRoot }), token);
        await File.WriteAllTextAsync(Path.Combine(linux, "linux-publish&upgrade&package.ps1"),
            "param($CurrentVersion,$NextVersion,$SourceDirectory,$RuntimeIdentifier,$PackageType,$PublishAot,$OssHost,$RootDirectory,$RefreshOpenClaw,$RefreshNodeModules)\n" +
            "if ($env:CLIENT_PUBLISH_UPGRADE_TYPE -cne 'mandatory' -or $env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION -cne '修复兼容性问题') { exit 8 }\n" +
            "Add-Content -LiteralPath (Join-Path $SourceDirectory 'runs.txt') -Value \"$RuntimeIdentifier|$CurrentVersion|$NextVersion|$PackageType|$RefreshOpenClaw|$RefreshNodeModules\"\n" +
            "if (Test-Path -LiteralPath (Join-Path $SourceDirectory ('fail-' + $RuntimeIdentifier))) { exit 7 }\n" +
            "$patch = Join-Path $RootDirectory 'OutputPatchPackage'; New-Item -ItemType Directory -Force -Path $patch | Out-Null\n" +
            "Set-Content -LiteralPath (Join-Path $patch ('patch_v' + $CurrentVersion + '_to_v' + $NextVersion + '.zip')) -Value ''\n" +
            "if (Test-Path -LiteralPath (Join-Path $SourceDirectory 'change-x64')) { $other = Join-Path (Split-Path $RootDirectory) 'linux-x64' 'OutputPatchPackage' 'patch_v1.0.3_to_v1.0.4.zip'; Set-Content -LiteralPath $other -Value ''; (Get-Item -LiteralPath $other).LastWriteTimeUtc = [DateTime]::UtcNow.AddSeconds(5) }\n", token);
        var armPatch = Path.Combine(outputRoot, "linux-arm64", "OutputPatchPackage");
        var x64Patch = Path.Combine(outputRoot, "linux-x64", "OutputPatchPackage");
        Directory.CreateDirectory(armPatch);
        Directory.CreateDirectory(x64Patch);
        await File.WriteAllTextAsync(Path.Combine(armPatch, "patch_v1.0.1_to_v1.0.2.zip"), "", token);
        await File.WriteAllTextAsync(Path.Combine(x64Patch, "patch_v1.0.0_to_v1.0.1.zip"), "", token);
        var profile = new AgentProfile { Name = "Multi packaging", Endpoint = model.Endpoint, Model = "fake-model", KeyEnvironmentVariable = keyName,
            WorkspaceRoot = root, Packaging = true };
        var logs = new ConcurrentQueue<string>();
        var options = new DesktopPackagingOptions("arm64", false, "", "", Upgrade: new("强制升级", "修复兼容性问题"));
        using var workspace = new HarnessWorkspace(new HarnessSettings(profile.Endpoint, profile.Model, keyName, "", profile), logs.Enqueue, () => source, () => scripts, () => options);
        await workspace.InitializeAsync(token);
        var runs = Path.Combine(source, "runs.txt");

        model.EnqueueTool("publish_latest_desktop_packages", new { });
        var manualDefault = (await workspace.SendAsync("发布默认架构", cancellationToken: token)).Approvals.Single();
        Check(manualDefault.Details.Contains("linux-arm64") && manualDefault.Details.Contains("Native AOT：关闭"),
            "unspecified architecture and AOT use manual packaging selections");
        options = options with { Architecture = "x64" };
        model.EnqueueText("not executed");
        await workspace.DecideAsync(manualDefault.Id, true, cancellationToken: token);
        Check(!File.Exists(runs) && logs.Any(s => s.Contains("changed after approval")), "changed default architecture requires a new approval");

        model.EnqueueTool("publish_latest_desktop_packages", new { architecture = "arm64" });
        var configApproval = (await workspace.SendAsync("发布 arm64", cancellationToken: token)).Approvals.Single();
        await File.WriteAllTextAsync(Path.Combine(win, "publish-config.json"), JsonSerializer.Serialize(new { LinuxRootDirectory = outputRoot, Extra = "changed" }), token);
        model.EnqueueText("not executed");
        await workspace.DecideAsync(configApproval.Id, true, cancellationToken: token);
        Check(!File.Exists(runs) && logs.Any(s => s.Contains("changed after approval")), "shared configuration changes invalidate Linux approval");

        model.EnqueueTool("publish_latest_desktop_packages", new { architecture = "arm,arm64,x64,x64", nextVersion = "" });
        var defaults = (await workspace.SendAsync("发布两个架构", cancellationToken: token)).Approvals;
        Check(defaults.Count == 2 && defaults[0].Details.Contains("当前版本：1.0.2") && defaults[0].Details.Contains("下次版本：1.0.3") &&
            defaults[1].Details.Contains("当前版本：1.0.1") && defaults[1].Details.Contains("下次版本：1.0.2"),
            "automatic target is computed separately and duplicate architecture aliases are deduplicated");
        await workspace.DecideAsync(defaults[0].Id, false, cancellationToken: token);
        model.EnqueueText("denied");
        await workspace.DecideAsync(defaults[1].Id, true, cancellationToken: token);
        Check(!File.Exists(runs), "denied default-version batch does not run");

        model.EnqueueTool("publish_latest_desktop_packages", new { architecture = "arm,x64", nextVersion = "1.0.3", downloadNodeModules = true });
        var approvals = (await workspace.SendAsync("发布arm,x64 升级包+安装包 下个版本号是 1.0.3", cancellationToken: token)).Approvals;
        Check(approvals.Count == 2 && approvals[0].Details.Contains("linux-arm64") && approvals[0].Details.Contains("当前版本：1.0.2") &&
            approvals[1].Details.Contains("linux-x64") && approvals[1].Details.Contains("当前版本：1.0.1") &&
            approvals.All(a => a.Details.Contains("下次版本：1.0.3") && a.Details.Contains("OpenClaw：使用缓存") && a.Details.Contains("node_modules：重新下载")), "batch has a separate approval, history and download choices for each architecture");
        var remaining = await workspace.DecideAsync(approvals[0].Id, true, cancellationToken: token);
        Check(remaining.Approvals.Count == 1 && !File.Exists(runs), "first approval alone does not start either architecture");
        model.EnqueueText("done");
        await workspace.DecideAsync(approvals[1].Id, true, cancellationToken: token);
        Check((await File.ReadAllLinesAsync(runs, token)).SequenceEqual(["linux-arm64|1.0.2|1.0.3|upgrade-installer|false|true", "linux-x64|1.0.1|1.0.3|upgrade-installer|false|true"]),
            "approved architectures run once in order with their own versions");

        model.EnqueueTool("publish_latest_desktop_packages", new { architecture = "arm64,x64", nextVersion = "1.0.4" });
        approvals = (await workspace.SendAsync("再次发布", cancellationToken: token)).Approvals;
        await workspace.DecideAsync(approvals[0].Id, false, cancellationToken: token);
        model.EnqueueText("denied");
        await workspace.DecideAsync(approvals[1].Id, true, cancellationToken: token);
        Check((await File.ReadAllLinesAsync(runs, token)).Length == 2, "denying one architecture blocks the entire batch");

        await File.WriteAllTextAsync(Path.Combine(source, "fail-linux-arm64"), "", token);
        model.EnqueueTool("publish_latest_desktop_packages", new { architecture = "arm64,x64", nextVersion = "1.0.4" });
        approvals = (await workspace.SendAsync("发布两个架构", cancellationToken: token)).Approvals;
        await workspace.DecideAsync(approvals[0].Id, true, cancellationToken: token);
        model.EnqueueText("failed");
        await workspace.DecideAsync(approvals[1].Id, true, cancellationToken: token);
        Check((await File.ReadAllLinesAsync(runs, token)).Length == 3 && logs.Any(s => s.Contains("后续架构未执行")) &&
            model.Requests.Last().Contains("remaining architectures not run"), "failure stops the batch and is reported to the model");
        File.Delete(Path.Combine(source, "fail-linux-arm64"));

        await File.WriteAllTextAsync(Path.Combine(source, "change-x64"), "", token);
        model.EnqueueTool("publish_latest_desktop_packages", new { architecture = "arm64,x64", nextVersion = "1.0.4" });
        approvals = (await workspace.SendAsync("发布两个架构", cancellationToken: token)).Approvals;
        await workspace.DecideAsync(approvals[0].Id, true, cancellationToken: token);
        model.EnqueueText("stopped");
        await workspace.DecideAsync(approvals[1].Id, true, cancellationToken: token);
        Check((await File.ReadAllLinesAsync(runs, token)).Length == 4 && model.Requests.Last().Contains("Completed: linux-arm64") &&
            model.Requests.Last().Contains("remaining architectures not run"), "changed second-architecture history prevents stale execution and reports partial completion");
        File.Delete(Path.Combine(source, "change-x64"));
        model.EnqueueTool("publish_latest_desktop_packages", new { architecture = "arm64,x64", nextVersion = "1.1.0" });
        approvals = (await workspace.SendAsync("发布两个架构", cancellationToken: token)).Approvals;
        model.EnqueueText("done");
        await workspace.ApproveSessionAsync(approvals[0].Id, cancellationToken: token);
        Check((await File.ReadAllLinesAsync(runs, token)).Length == 6, "session approval runs each architecture once without duplicate tool responses");
        model.EnqueueTool("publish_latest_desktop_packages", new { architecture = "arm64,x64", nextVersion = "1.1.1" });
        model.EnqueueText("done");
        var automatic = await workspace.SendAsync("发布两个架构", cancellationToken: token);
        Check(automatic.Approvals.Count == 0 && (await File.ReadAllLinesAsync(runs, token)).Length == 8,
            "existing session approval automatically processes the batch once");
        workspace.RevokeSessionApproval();
        Console.WriteLine("Agent multi-architecture packaging checks passed.");
    }

    static void CheckPackagingVersionReader(string root)
    {
        var outputRoot = Path.Combine(root, "packaging-version-output");
        var patchDirectory = Path.Combine(outputRoot, "OutputPatchPackage");
        Directory.CreateDirectory(patchDirectory);
        Check(PackagingVersionReader.GetLatestPatchVersions(outputRoot) is null,
            "packaging version reader reports no prior patch output");
        Check(PackagingVersionReader.IncrementVersion("1.0.99") == "1.1.0" &&
            PackagingVersionReader.IncrementVersion("1.99.99") == "2.0.0",
            "packaging version increment carries at 100 across version segments");

        var olderPatch = Path.Combine(patchDirectory, "patch_v1.0.98_to_v1.0.99.zip");
        var latestPatch = Path.Combine(patchDirectory, "patch_v1.0.99_to_v1.1.0.zip");
        File.WriteAllBytes(olderPatch, []);
        File.WriteAllBytes(latestPatch, []);
        File.SetLastWriteTimeUtc(olderPatch, DateTime.UtcNow.AddMinutes(-2));
        File.SetLastWriteTimeUtc(latestPatch, DateTime.UtcNow);
        var versions = PackagingVersionReader.GetLatestPatchVersions(outputRoot);
        Check(versions == ("1.1.0", "1.1.1"),
            "packaging version reader uses the target version from the most recently written patch zip");

        var invalidPatch = Path.Combine(patchDirectory, "patch_v1.1.99_to_v1.1.100.zip");
        File.WriteAllBytes(invalidPatch, []);
        File.SetLastWriteTimeUtc(invalidPatch, DateTime.UtcNow.AddMinutes(1));
        try
        {
            PackagingVersionReader.GetLatestPatchVersions(outputRoot);
            throw new InvalidOperationException("FAIL: invalid package version was accepted");
        }
        catch (InvalidDataException) { }
        Console.WriteLine("Packaging version reader checks passed.");
    }

    static async Task CheckInteractiveTasksAsync(FakeModel model, string root, string keyName, CancellationToken ct)
    {
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(ct);
        deadline.CancelAfter(TimeSpan.FromSeconds(30));
        var token = deadline.Token;
        var runner = new PowerShellTaskRunner();
        var events = new ConcurrentQueue<bool>();
        var requests = new ConcurrentQueue<bool>();
        var output = new CollectingProgress();
        runner.InputAvailabilityChanged += events.Enqueue;
        runner.InputRequested += () => requests.Enqueue(true);
        var script = Path.Combine(root, "interactive-check.ps1");
        await File.WriteAllTextAsync(script, "param($CurrentVersion,$NextVersion,$OssHost)\nWrite-Output 'started-interactive-test'\n$v = Read-Host ([string]::Concat([char]0x8BF7,[char]0x8F93,[char]0x5165))\nWrite-Host ('value=' + $v)\nWrite-Host 'before-pause'\ncmd.exe /c pause\nWrite-Host 'interactive-finished'", token);
        using var runCancellation = CancellationTokenSource.CreateLinkedTokenSource(token);
        var run = runner.RunAsync(script, "1.0.0", "1.0.1", "", output, runCancellation.Token);
        try
        {
            await WaitForOutputAsync(output, "\u8bf7\u8f93\u5165", token);
            while (requests.IsEmpty) await Task.Delay(20, token);
            Check(events.TryPeek(out var available) && available, "interactive task exposes local input");
            await runner.SendInputAsync("\u786e\u8ba4", token);
            await WaitForOutputAsync(output, "before-pause", token);
            await runner.SendInputAsync("", token);
            Check(await run == 0 && output.Text.Contains("value=\u786e\u8ba4") && output.Text.Contains("interactive-finished"), "Read-Host and cmd pause accept input");
        }
        catch
        {
            Console.WriteLine("Interactive test output: " + output.Text + "; events: " + string.Join(",", events) + "; state: " + run.Status);
            throw;
        }
        finally
        {
            if (!run.IsCompleted) runCancellation.Cancel();
            try { await run; } catch (OperationCanceledException) { }
        }
        Check(events.Last() == false, "interactive input unavailable after process exit");
        Check(requests.Count == 1 && !output.Text.Contains("__CPA_INPUT_"), "Read-Host emits one internal input request without exposing its marker");
        try { await runner.SendInputAsync("stale", token); throw new Exception("FAIL: input accepted after exit"); }
        catch (InvalidOperationException) { }

        var argumentScript = Path.Combine(root, "interactive-arguments.ps1");
        var argumentOutput = new CollectingProgress();
        await File.WriteAllTextAsync(argumentScript, "param($CurrentVersion,$NextVersion,$OssHost)\nWrite-Output ('HOST:' + $OssHost)\nexit 7", token);
        var argument = "value'; Write-Output 'unexpected-command";
        var exitCode = await runner.RunAsync(argumentScript, "1.0.0", "1.0.1", argument, argumentOutput, token);
        Check(exitCode == 7 && argumentOutput.Text.Contains("HOST:" + argument), "interactive wrapper preserves exit code and literal arguments");

        var secureOutput = new CollectingProgress();
        var secureCode = await runner.RunProcessAsync(PowerShellTaskRunner.ResolvePowerShell(), ["-NoProfile", "-Command", "Read-Host 'password' -AsSecureString"],
            root, secureOutput, token, interactive: true);
        Check(secureCode != 0 && !secureOutput.Text.Contains("#< CLIXML") && !secureOutput.Text.Contains("<Objs Version="), "unsupported masked input fails explicitly without raw CLIXML");

        var streamOutput = new CollectingProgress();
        var streamCode = await runner.RunProcessAsync(PowerShellTaskRunner.ResolvePowerShell(), ["-NoProfile", "-Command",
            "Write-Progress -Activity '中文打包进度' -Status '处理中'; Write-Information '中文信息流' -InformationAction Continue; Write-Warning '中文警告'"],
            root, streamOutput, token, interactive: true);
        Check(streamCode == 0 && streamOutput.Text.Contains("中文信息流") && streamOutput.Text.Contains("中文警告") &&
            streamOutput.Text.Contains("中文打包进度") && streamOutput.Text.Contains("处理中") &&
            !streamOutput.Text.Contains("#< CLIXML") && !streamOutput.Text.Contains("<Objs Version="), "PowerShell streams render readable text instead of CLIXML or mojibake");

        var cancelledOutput = new CollectingProgress();
        using (var cancellation = CancellationTokenSource.CreateLinkedTokenSource(token))
        {
            var waiting = runner.RunProcessAsync(PowerShellTaskRunner.ResolvePowerShell(), ["-NoProfile", "-Command", "$v = Read-Host 'Waiting for input'"],
                root, cancelledOutput, cancellation.Token, interactive: true);
            await WaitForOutputAsync(cancelledOutput, "Waiting for input", token);
            cancellation.Cancel();
            await ExpectCancellationAsync(waiting, "cancel interactive prompt");
            try { await runner.SendInputAsync("stale", token); throw new Exception("FAIL: cancelled input accepted"); }
            catch (InvalidOperationException) { }
        }

        var profile = new AgentProfile { Name = "Interactive", Endpoint = model.Endpoint, Model = "fake-model", KeyEnvironmentVariable = keyName,
            WorkspaceRoot = root, ScriptsDirectory = root, Terminal = true, Packaging = true };
        using var workspace = new HarnessWorkspace(new HarnessSettings(profile.Endpoint, profile.Model, keyName, "", profile), output.Report,
            desktopPackagingOptionsProvider: SampleDesktopOptions);
        var inputAvailable = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        workspace.ScriptInputAvailabilityChanged += available => { if (available) inputAvailable.TrySetResult(); };
        await workspace.InitializeAsync(token);
        model.EnqueueTool("run_terminal", new { command = "$v = Read-Host 'Local prompt'; Set-Content -LiteralPath 'interactive-answer.txt' -Value $v" });
        var approval = (await workspace.SendAsync("run interactive command", cancellationToken: token)).Approvals.Single();
        model.EnqueueText("interactive command done");
        var approved = workspace.DecideAsync(approval.Id, true, cancellationToken: token);
        await inputAvailable.Task.WaitAsync(token);
        await WaitForOutputAsync(output, "Local prompt", token);
        await workspace.SendScriptInputAsync("local-only-answer", token);
        await approved;
        Check((await File.ReadAllTextAsync(Path.Combine(root, "interactive-answer.txt"), token)).Trim() == "local-only-answer", "approved terminal receives user input");
        Check(!model.Requests.Last().Contains("local-only-answer"), "interactive input is not sent to model");
        var pluginRoot = Path.Combine(root, "win-package");
        Directory.CreateDirectory(pluginRoot);
        await File.WriteAllTextAsync(Path.Combine(root, "publish-root-config.ps1"), "", token);
        await File.WriteAllTextAsync(Path.Combine(pluginRoot, "publish-config.json"), JsonSerializer.Serialize(new { RootDirectory = root }), token);
        await File.WriteAllTextAsync(Path.Combine(pluginRoot, "publish-upgrade-package-win-x64.ps1"),
            "param($CurrentVersion,$NextVersion,$OssHost)\n$v = Read-Host 'Plugin prompt'\n[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'plugin-answer.txt'), ($v + '|' + $env:CLIENT_PUBLISH_UPGRADE_TYPE + '|' + $env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION))", token);
        var pluginReady = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        workspace.ScriptInputAvailabilityChanged += available => { if (available) pluginReady.TrySetResult(); };
        model.EnqueueTool("run_task_plugin", new { task = "windows-package", runtimeIdentifier = "win-x64", currentVersion = "1.0.0", nextVersion = "1.0.1", ossHost = "" });
        approval = (await workspace.SendAsync("run interactive packaging", cancellationToken: token)).Approvals.Single();
        model.EnqueueText("packaging complete");
        var plugin = workspace.DecideAsync(approval.Id, true, cancellationToken: token);
        await pluginReady.Task.WaitAsync(token);
        await WaitForOutputAsync(output, "Plugin prompt", token);
        await workspace.SendScriptInputAsync("plugin-confirmed", token);
        await plugin;
        Check((await File.ReadAllTextAsync(Path.Combine(pluginRoot, "plugin-answer.txt"), token)).Trim() == "plugin-confirmed|optional|" + SampleUpgrade().Description,
            "审批后的插件应收到交互输入及本次升级信息");
        Check(!model.Requests.Last().Contains("plugin-confirmed"), "packaging input is not sent to model");
        Console.WriteLine("PASS: interactive PowerShell and batch input, cancellation and model isolation");
    }

    static async Task WaitForOutputAsync(CollectingProgress output, string text, CancellationToken ct)
    {
        while (!output.Text.Contains(text, StringComparison.OrdinalIgnoreCase)) await Task.Delay(20, ct);
    }

    static async Task CheckScriptInputRunnerAsync(string root, CancellationToken ct)
    {
        var runner = new PowerShellTaskRunner();
        var output = new CollectingProgress();
        var events = new ConcurrentQueue<bool>();
        var promptCount = 0;
        runner.InputAvailabilityChanged += events.Enqueue;
        runner.InputRequested += () => Interlocked.Increment(ref promptCount);
        var script = Path.Combine(root, "two-prompts.ps1");
        await File.WriteAllTextAsync(script, "param($CurrentVersion,$NextVersion,$OssHost)\nWrite-Output 'started'\n$a = Read-Host 'first'\nWrite-Output ('first=' + $a)\n$b = Read-Host 'second'\nWrite-Output ('second=' + $b)\n", ct);
        var run = runner.RunAsync(script, "1.0.0", "1.0.1", "", output, ct);
        while (Volatile.Read(ref promptCount) < 1) await Task.Delay(20, ct);
        Check(events.TryPeek(out var available) && available && output.Text.Contains("first"), "first prompt is reported while input is available");
        await runner.SendInputAsync("one", ct);
        while (Volatile.Read(ref promptCount) < 2) await Task.Delay(20, ct);
        await runner.SendInputAsync("two", ct);
        Check(await run == 0 && output.Text.Contains("first=one") && output.Text.Contains("second=two") && promptCount == 2 &&
            events.Last() == false && !output.Text.Contains("__CPA_INPUT_"), "two Read-Host prompts preserve output and do not leak internal markers");
        var commandOutput = new CollectingProgress();
        var before = promptCount;
        var command = runner.RunProcessAsync(PowerShellTaskRunner.ResolvePowerShell(), ["-NoProfile", "-Command", "$value = Read-Host 'command'; Write-Output ('value=' + $value)"],
            root, commandOutput, ct, interactive: true);
        while (Volatile.Read(ref promptCount) == before) await Task.Delay(20, ct);
        await runner.SendInputAsync("ok", ct);
        Check(await command == 0 && commandOutput.Text.Contains("value=ok") && !commandOutput.Text.Contains("__CPA_INPUT_"),
            "interactive terminal commands report Read-Host without leaking internal markers");
        using (var cancellation = CancellationTokenSource.CreateLinkedTokenSource(ct))
        {
            before = promptCount;
            var cancelled = runner.RunProcessAsync(PowerShellTaskRunner.ResolvePowerShell(), ["-NoProfile", "-Command", "$value = Read-Host 'cancel'"],
                root, new CollectingProgress(), cancellation.Token, interactive: true);
            while (Volatile.Read(ref promptCount) == before) await Task.Delay(20, ct);
            cancellation.Cancel();
            await ExpectCancellationAsync(cancelled, "cancel while waiting for script input");
            Check(events.Last() == false, "cancelling a prompt disables input");
            try { await runner.SendInputAsync("stale", ct); throw new Exception("FAIL: cancelled task accepted input"); }
            catch (InvalidOperationException) { }
        }
        Console.WriteLine("Script input runner checks passed.");
    }

    static async Task CheckScriptInputUiAsync(FakeModel model, string root, string keyName, CancellationToken ct)
    {
        if (!OperatingSystem.IsWindows()) throw new PlatformNotSupportedException("This fixture exercises the Windows desktop UI.");
        var completion = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var thread = new Thread(() =>
        {
            using var stop = CancellationTokenSource.CreateLinkedTokenSource(ct);
            try
            {
                AppBuilder.Configure<Application>().UsePlatformDetect().SetupWithoutStarting();
                Application.Current!.Styles.Add(new FluentTheme());
                SynchronizationContext.SetSynchronizationContext(new AvaloniaSynchronizationContext());
                Dispatcher.UIThread.Post(async () =>
                {
                    Window? window = null;
                    AgentWorkspaceViewModel? ui = null;
                    try
                    {
                        var store = new PlatformStore(Path.Combine(root, "input-ui-cache"));
                        var profile = new AgentProfile { Name = "Input UI", Endpoint = model.Endpoint, Model = "fake-model", KeyEnvironmentVariable = keyName,
                            WorkspaceRoot = root, Terminal = true };
                        store.SaveProfiles([profile]);
                        ui = new AgentWorkspaceViewModel(store);
                        var view = new AgentView(ui);
                        window = new Window { Width = 980, Height = 720, ShowInTaskbar = false, Content = view };
                        window.Show();
                        await ui.InitializeOnStartupAsync();
                        var panel = view.FindControl<Expander>("ScriptInteraction")!;
                        Check(!panel.IsExpanded && !ui.IsScriptInteractionExpanded, "script interaction defaults to collapsed");
                        model.EnqueueTool("run_terminal", new { command = "Write-Output 'started'; Start-Sleep -Seconds 2; $first = Read-Host 'first'; Start-Sleep -Seconds 1; $second = Read-Host 'second'; Write-Output 'finished'" });
                        ui.Input = "run interactive script";
                        await ui.SendCommand.ExecuteAsync(null);
                        var approval = ui.ChatItems.Single(item => item.IsPendingApproval);
                        model.EnqueueText("done");
                        var running = ui.AllowOnceCommand.ExecuteAsync(approval);
                        while (!ui.IsScriptInputAvailable) await Task.Delay(20, ct);
                        Check(!panel.IsExpanded, "running without a prompt does not expand the panel");
                        panel.IsExpanded = true;
                        Check(ui.IsScriptInteractionExpanded, "user can manually expand the panel");
                        panel.IsExpanded = false;
                        Check(!ui.IsScriptInteractionExpanded, "user can manually collapse the panel");
                        while (!ui.IsScriptInteractionExpanded) await Task.Delay(20, ct);
                        Check(panel.IsExpanded && ui.TaskLog.Contains("first"), "Read-Host opens the panel with its prompt");
                        ui.ScriptInput = "private-local-ui-input-438";
                        await ui.SendScriptInputCommand.ExecuteAsync(null);
                        Check(!panel.IsExpanded, "successful input collapses the panel");
                        while (!ui.IsScriptInteractionExpanded) await Task.Delay(20, ct);
                        Check(panel.IsExpanded && ui.TaskLog.Contains("second"), "subsequent prompt reopens the panel");
                        ui.ScriptInput = "";
                        await ui.SendScriptInputCommand.ExecuteAsync(null);
                        await running;
                        Check(!ui.IsScriptInputAvailable && !ui.IsScriptInteractionExpanded && !ui.TaskLog.Contains("__CPA_INPUT_"),
                            "completion hides the panel and keeps internal markers out of logs");
                        Check(!model.Requests.Last().Contains("private-local-ui-input-438"), "script input is not automatically sent to the model");
                        completion.TrySetResult();
                    }
                    catch (Exception ex) { completion.TrySetException(ex); }
                    finally { if (ui is not null) await ui.CloseAsync(); window?.Close(); stop.Cancel(); }
                });
                Dispatcher.UIThread.MainLoop(stop.Token);
            }
            catch (Exception ex) { completion.TrySetException(ex); }
        });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        await completion.Task.WaitAsync(ct);
        thread.Join();
        Console.WriteLine("Script interaction UI checks passed.");
    }

    static async Task CheckModelMenuAsync(AgentView view, AgentWorkspaceViewModel ui, AgentProfile profile,
        PlatformStore store, string keyName, Func<Task> layoutAsync, CancellationToken ct)
    {
        var settings = view.FindControl<AgentSettingsView>("SettingsView")!;
        var sidebarSettings = view.FindControl<Button>("SettingsButton")!;
        static void Click(Button button) => button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        T Field<T>(string name) where T : Control => settings.FindControl<T>(name)
            ?? throw new InvalidOperationException("Missing settings control: " + name);
        var modelButton = view.FindControl<Button>("ModelSettingsButton")!;
        async Task<Button[]> OpenModelMenuAsync()
        {
            modelButton.Focus();
            modelButton.RaiseEvent(new KeyEventArgs { RoutedEvent = InputElement.KeyDownEvent, Key = Key.Enter });
            await layoutAsync();
            Check(modelButton.Flyout!.IsOpen && !settings.IsVisible, "composer model switcher is an in-place popup");
            return view.FindControl<ItemsControl>("ModelChoices")!.GetVisualDescendants().OfType<Button>()
                .Where(b => b.Classes.Contains("choose-model")).ToArray();
        }
        Check((await OpenModelMenuAsync()).Length == 1, "legacy profiles surface their single model");
        Click(view.FindControl<Button>("ManageModelsButton")!);
        await layoutAsync();
        Click(Field<Button>("AddModelButton"));
        var provider = Field<ComboBox>("ProviderPicker");
        Check(ui.IsAddingModel && ui.OtherModels.Single().Model == "updated-before-first-send" &&
            ui.Endpoint == "" && ui.KeyEnvironmentVariable == "", "adding a connection never carries another provider's credentials");
        foreach (var preset in ModelPreset.All.Where(p => p.Endpoint.Length != 0))
        {
            provider.SetCurrentValue(ComboBox.SelectedItemProperty, preset);
            Check(ui.Endpoint == preset.Endpoint && ui.Model == preset.Model && ui.KeyEnvironmentVariable == preset.KeyEnvironmentVariable,
                "provider preset supplies editable connection defaults: " + preset.Name);
            new ModelConnection(preset.Endpoint, preset.Model, preset.KeyEnvironmentVariable).Validate();
        }
        Click(Field<Button>("CancelAddModelButton"));
        Check(!ui.IsAddingModel && !ui.HasOtherModels && ui.Model == "updated-before-first-send", "cancel restores the prior model");
        Click(Field<Button>("AddModelButton"));
        Field<TextBox>("EndpointInput").SetCurrentValue(TextBox.TextProperty, profile.Endpoint);
        Field<TextBox>("ModelInput").SetCurrentValue(TextBox.TextProperty, ui.OtherModels.Single().Model);
        Field<TextBox>("KeyNameInput").SetCurrentValue(TextBox.TextProperty, profile.KeyEnvironmentVariable);
        Click(Field<Button>("SaveSettingsButton"));
        Check(settings.IsVisible && !store.OtherModelsFor(profile.Id).Any(), "duplicate models cannot replace the saved connection list");
        await using var secondModel = new FakeModel { ExpectedApiKey = "second-test-key" };
        Field<TextBox>("EndpointInput").SetCurrentValue(TextBox.TextProperty, secondModel.Endpoint);
        Field<TextBox>("ModelInput").SetCurrentValue(TextBox.TextProperty, "post-interaction-model");
        Field<TextBox>("KeyNameInput").SetCurrentValue(TextBox.TextProperty, keyName + "_SECOND");
        Click(Field<Button>("TestModelButton"));
        Check(Field<TextBlock>("Feedback").Text!.Contains("未找到环境变量") && secondModel.Requests.Count == 0,
            "a missing second key never falls back to the first model credential");
        Environment.SetEnvironmentVariable(keyName + "_SECOND", "second-test-key");
        secondModel.EnqueueText("OK");
        Click(Field<Button>("TestModelButton"));
        while (!Field<Button>("TestModelButton").IsEnabled) await Task.Delay(20, ct);
        using (var probe = JsonDocument.Parse(secondModel.Requests.Single()))
        {
            Check(Field<TextBlock>("Feedback").Text!.Contains("连接成功") &&
                probe.RootElement.GetProperty("model").GetString() == "post-interaction-model" &&
                probe.RootElement.GetProperty("messages").GetArrayLength() == 1 &&
                !probe.RootElement.TryGetProperty("tools", out _) && !secondModel.Requests.Single().Contains("hello chat"),
                "connection probe reaches the selected service without chat content or tools");
        }
        Click(Field<Button>("SaveSettingsButton"));
        await layoutAsync();
        Check(!settings.IsVisible && store.LoadProfiles().Single().Model == "post-interaction-model" &&
            ui.ChatItems.Count == 2, "model shortcut saves the edited profile without replacing the current conversation");
        Check(ui.ActiveModel == "updated-before-first-send", "composer shows the active model until a new session opens");

        Check(ui.CanEditSettings && ui.Status.Contains("新会话将使用最新设置"),
            "saved profile changes remain available and clearly apply to new sessions");
        Check(view.FindControl<Button>("NewConversationButton")!.IsEnabled,
            "new-conversation button is enabled after the first interaction");
        await ui.NewConversationCommand.ExecuteAsync(null);
        Check(ui.IsConnected && ui.ChatItems.Count == 0 && ui.Sessions.Count == 1 && ui.CanSend &&
            !ui.CanStartNewConversation,
            "new conversation preserves prior history and opens a blank unsaved workspace");
        var reopened = new AgentWorkspaceViewModel(new PlatformStore(store.Root));
        Check(reopened.Model == "post-interaction-model" && reopened.OtherModels.Single().Model == "updated-before-first-send" &&
            reopened.EnableFiles && reopened.EnableTerminal, "the default and alternatives survive restart with the same tool profile");
        var firstSession = ui.Sessions.Single();
        await ui.SwitchToSessionAsync(firstSession);
        Check(ui.ActiveModel == "updated-before-first-send" && ui.Model == "post-interaction-model" && ui.ChatItems.Count == 2,
            "a saved alternative resumes its own history without rewriting the default");
        var switchOptions = await OpenModelMenuAsync();
        Check(switchOptions.Length == 2 && switchOptions.Count(b => b.DataContext is ModelChoice { IsCurrent: true }) == 1,
            "multi-model popup marks the actual live model");
        Click(switchOptions.Single(b => b.DataContext is ModelChoice { IsCurrent: false }));
        while (ui.IsBusy) await Task.Delay(20, ct);
        await layoutAsync();
        Check(ui.ActiveModel == "post-interaction-model" && ui.IsChatEmpty && !modelButton.Flyout!.IsOpen,
            "switching away from an active chat starts a clean conversation");
        secondModel.EnqueueText("isolated response");
        ui.Input = "question for service two";
        await ui.SendCommand.ExecuteAsync(null);
        Check(secondModel.Requests.Count == 2 && secondModel.CorrectAuthorization &&
            !File.ReadAllText(Path.Combine(store.Root, "profiles.json")).Contains("second-test-key") &&
            !secondModel.Requests.Last().Contains("hello chat") &&
            ui.ChatItems.Last().Text == "isolated response", "only the new prompt reaches the second provider");
        secondModel.AssertHealthy();
        await ui.SwitchModelAsync(ui.OtherModels.Single());
        Check(ui.ActiveModel == "updated-before-first-send" && ui.IsChatEmpty && ui.AsksForApproval,
            "model picker can make a saved alternative the default without granting tools");
        var updatedBinding = ui.Profiles.Single().Binding;
        Button OtherModelButton(string style) => Field<ItemsControl>("OtherModelList")
            .GetVisualDescendants().OfType<Button>().Single(b => b.Classes.Contains(style));
        Click(sidebarSettings);
        await layoutAsync();
        Click(OtherModelButton("edit-model"));
        Check(ui.Model == "post-interaction-model" && ui.OtherModels.Single().Model == "updated-before-first-send",
            "editing another model swaps the working default without losing the previous one");
        await layoutAsync();
        Click(OtherModelButton("edit-model"));
        await layoutAsync();
        Click(OtherModelButton("remove-model"));
        Click(Field<Button>("BackButton"));
        Check(Field<Button>("DiscardButton").IsVisible && !ui.HasOtherModels,
            "removing only a secondary model counts as a pending edit");
        Click(Field<Button>("DiscardButton"));
        Check(!settings.IsVisible && ui.OtherModels.Single().Model == "post-interaction-model",
            "discarding restores removed models");
        Click(sidebarSettings);
        await layoutAsync();
        Click(OtherModelButton("remove-model"));
        Click(Field<Button>("SaveSettingsButton"));
        Check(!settings.IsVisible && !new AgentWorkspaceViewModel(new PlatformStore(store.Root)).HasOtherModels &&
            ui.Profiles.Single().Binding == updatedBinding && store.Search("", profile.Id).Count == 2,
            "removing a connection persists without deleting chats or changing the primary binding");
    }

    static void CheckComposerAtBottom(AgentView view)
    {
        var composer = view.FindControl<Border>("Composer")!;
        var bottom = composer.TranslatePoint(new Point(0, composer.Bounds.Height), view);
        Check(composer.IsEffectivelyVisible && bottom is { } edge && Math.Abs(view.Bounds.Height - edge.Y - 16) <= 1,
            "the composer stays at the bottom of the workspace with its 16-pixel margin");
    }

    static async Task CheckChatInteractionAsync(FakeModel model, string root, string keyName, CancellationToken ct, bool historyOrderOnly = false)
    {
        if (historyOrderOnly)
        {
            var now = new DateTimeOffset(2026, 11, 20, 12, 0, 0, TimeSpan.Zero);
            foreach (var (elapsed, expected) in new[]
            {
                (TimeSpan.FromSeconds(-1), "刚刚"), (TimeSpan.FromSeconds(59), "刚刚"),
                (TimeSpan.FromMinutes(1), "1分钟前"), (TimeSpan.FromMinutes(59), "59分钟前"),
                (TimeSpan.FromHours(2), "2小时前"), (TimeSpan.FromHours(23), "23小时前"),
                (TimeSpan.FromDays(3), "3天前"), (TimeSpan.FromDays(29), "29天前"),
                (TimeSpan.FromDays(30), "1个月前"), (TimeSpan.FromDays(365), "1年前")
            })
                Check(SessionRelativeTimeConverter.Format(now - elapsed, now) == expected, "relative history time: " + expected);
            Check(SessionRelativeTimeConverter.Format(now.ToOffset(TimeSpan.FromHours(8)).AddHours(-2), now) == "2小时前",
                "relative history time accounts for timestamp offsets");
        }
        if (!OperatingSystem.IsWindows())
        {
            Console.WriteLine("SKIP: live chat window checks require Windows.");
            return;
        }

        var completion = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var thread = new Thread(() =>
        {
            using var stop = CancellationTokenSource.CreateLinkedTokenSource(ct);
            try
            {
                AppBuilder.Configure<Application>().UsePlatformDetect().SetupWithoutStarting();
                Application.Current!.Styles.Add(new FluentTheme());
                SynchronizationContext.SetSynchronizationContext(new AvaloniaSynchronizationContext());
                Dispatcher.UIThread.Post(async () =>
                {
                    Window? window = null;
                    AgentWorkspaceViewModel? ui = null;
                    try
                    {
                        var store = new PlatformStore(Path.Combine(root, "chat-ui-cache"));
                        var profile = new AgentProfile { Name = "Chat checks", Endpoint = model.Endpoint, Model = "fake-model", KeyEnvironmentVariable = keyName,
                            WorkspaceRoot = root, Files = true, Terminal = true };
                        store.SaveProfiles([profile]);
                        ui = new AgentWorkspaceViewModel(store);
                        var view = new AgentView(ui);
                        window = new Window { Width = 980, Height = 720, ShowInTaskbar = false, Content = view };
                        window.Show();
                        window.UpdateLayout();
                        Check(view.FindControl<StackPanel>("SidebarContent")!.Margin.Right >= 16,
                            "sidebar content has clearance from the vertical scrollbar");
                        async Task LayoutAsync()
                        {
                            window.UpdateLayout();
                            await Dispatcher.UIThread.InvokeAsync(() => { }, DispatcherPriority.Background);
                            window.UpdateLayout();
                        }
                        await LayoutAsync();
                        var details = view.FindControl<Border>("DetailsPanel")!;
                        var composer = view.FindControl<TextBox>("ChatInput")!;
                        void Press(Key key, KeyModifiers modifiers = KeyModifiers.None) =>
                            composer.RaiseEvent(new KeyEventArgs { RoutedEvent = InputElement.KeyDownEvent, Key = key, KeyModifiers = modifiers });
                        var toggle = view.FindControl<Avalonia.Controls.Primitives.ToggleButton>("DetailsToggle")!;
                        var sidebarSplitter = view.FindControl<GridSplitter>("SidebarSplitter")!;
                        var detailsSplitter = view.FindControl<GridSplitter>("DetailsSplitter")!;
                        Check(!details.IsVisible && toggle.IsChecked == false && !detailsSplitter.IsVisible &&
                            !view.FindControl<ScrollViewer>("ChatScroll")!.IsVisible, "empty workspace opens without a detail panel or transcript");
                        CheckComposerAtBottom(view);
                        Press(Key.B, KeyModifiers.Control);
                        await LayoutAsync();
                        Check(!ui.IsSidebarVisible && !sidebarSplitter.IsVisible, "Ctrl+B hides the session sidebar");
                        Press(Key.K, KeyModifiers.Control);
                        await LayoutAsync();
                        Check(ui.IsSidebarVisible && sidebarSplitter.IsVisible, "Ctrl+K brings back history search");
                        toggle.IsChecked = true;
                        await LayoutAsync();
                        var initialDetailsWidth = details.Bounds.Width;
                        Check(details.IsVisible && toggle.IsChecked == true && initialDetailsWidth >= 300,
                            "task details respect the minimum width when opened");
                        window.Width = 1280;
                        await LayoutAsync();
                        Check(details.Bounds.Width > initialDetailsWidth + 20,
                            "task details expand when the workspace window becomes wider");
                        window.Width = 980;
                        await LayoutAsync();
                        Check(sidebarSplitter.ResizeDirection == GridResizeDirection.Columns && sidebarSplitter.ResizeBehavior == GridResizeBehavior.PreviousAndNext &&
                            detailsSplitter.ResizeDirection == GridResizeDirection.Columns && detailsSplitter.ResizeBehavior == GridResizeBehavior.PreviousAndNext &&
                            detailsSplitter.IsVisible, "both side panels expose column-resizing splitters");
                        toggle.IsChecked = false;
                        await LayoutAsync();
                        Check(!details.IsVisible && !detailsSplitter.IsVisible && !ui.IsDetailsVisible && view.FindControl<Border>("Composer")!.Bounds.Width > 500,
                            "hiding task details expands the conversation");
                        toggle.IsChecked = true;
                        await LayoutAsync();
                        Check(details.IsVisible && ui.IsDetailsVisible, "task details reopen from the toolbar");
                        toggle.IsChecked = false;
                        await LayoutAsync();
                        var settings = view.FindControl<AgentSettingsView>("SettingsView")!;
                        var sidebarSettings = view.FindControl<Button>("SettingsButton")!;
                        var workspace = view.FindControl<Grid>("WorkspaceGrid")!;
                        Check(sidebarSettings.IsEffectivelyVisible && !settings.IsVisible &&
                            !workspace.GetVisualDescendants().OfType<Expander>().Any(c => c.Name is "AgentSettings" or "AgentCapabilities"),
                            "sidebar contains a single settings entry instead of inline configuration lists");
                        void Click(Button button) => button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                        var approvalButton = view.FindControl<Button>("ApprovalModeButton")!;
                        async Task OpenApprovalMenuAsync(string selected)
                        {
                            approvalButton.Focus();
                            approvalButton.RaiseEvent(new KeyEventArgs { RoutedEvent = InputElement.KeyDownEvent, Key = Key.Enter });
                            await LayoutAsync();
                            Check(approvalButton.Flyout!.IsOpen && !settings.IsVisible && workspace.IsVisible,
                                "composer opens an approval popup without navigating away");
                            foreach (var name in new[] { "Ask", "Assisted", "Full" })
                                Check(view.FindControl<Control>(name + "Check")!.IsEffectivelyVisible == (name == selected),
                                    "approval checkmark reflects current mode: " + name + " / " + selected);
                        }
                        async Task ChooseApprovalAsync(string option, ToolApprovalMode expected, string label)
                        {
                            Click(view.FindControl<Button>(option + "Option")!);
                            await LayoutAsync();
                            Check(!approvalButton.Flyout!.IsOpen && !settings.IsVisible && ui.ApprovalMode == expected &&
                                view.FindControl<TextBlock>("ApprovalLabel")!.Text == label, "approval popup applies " + option);
                        }
                        T Field<T>(string name) where T : Control => settings.FindControl<T>(name)
                            ?? throw new InvalidOperationException("Missing settings control: " + name);
                        if (!historyOrderOnly)
                        {
                            ui.Input = "draft before settings";
                            Click(sidebarSettings);
                            await LayoutAsync();
                            var sections = Field<ListBox>("Sections");
                            Check(!workspace.IsVisible && settings.IsEffectivelyVisible && sections.SelectedIndex == 0 &&
                                Field<TextBox>("EndpointInput").Text == profile.Endpoint &&
                                settings.GetVisualDescendants().OfType<TextBox>().Count(t => t.IsEffectivelyVisible) == 3,
                                "model connection shows only the three required fields");
                            Press(Key.N, KeyModifiers.Control);
                            Press(Key.Escape);
                            await LayoutAsync();
                            Check(workspace.IsVisible && !settings.IsVisible && ui.Input == "draft before settings",
                                "Escape returns to the composer and leaves the draft intact");
                            await OpenApprovalMenuAsync("Ask");
                            Check(ui.Input == "draft before settings" && !ui.IsConnected,
                                "opening the popup does not establish a connection or change the draft");
                            view.FindControl<Avalonia.Controls.Primitives.ToggleButton>("ApprovalHelp")!.IsChecked = true;
                            await LayoutAsync();
                            Click(view.FindControl<Button>("ToolSettingsButton")!);
                            await LayoutAsync();
                            var searchInput = Field<TextBox>("SearchInput");
                            Check(sections.SelectedIndex == 1 && !searchInput.IsEffectivelyVisible &&
                                Field<ToggleSwitch>("FilesToggle").IsChecked == true && Field<ToggleSwitch>("TerminalToggle").IsChecked == true,
                                "explicit tools link shows configured tools and hides unused search fields");
                            var pathButton = Field<Button>("WorkspacePathButton");
                            Check(ToolTip.GetTip(pathButton)?.ToString() == root, "workspace path tooltip shows the complete file boundary");
                            Click(pathButton);
                            await LayoutAsync();
                            Check(sections.SelectedIndex == 0 && Field<TextBox>("WorkspaceInput").IsEffectivelyVisible,
                                "file permissions link directly to the workspace directory");
                            Field<Expander>("WorkspaceSection").IsExpanded = false;
                            sections.SelectedIndex = 1;
                            Field<ToggleSwitch>("SearchToggle").SetCurrentValue(ToggleSwitch.IsCheckedProperty, true);
                            Click(Field<Button>("SaveSettingsButton"));
                            await LayoutAsync();
                            Check(settings.IsVisible && searchInput.IsEffectivelyVisible && Field<TextBlock>("Feedback").Text!.Contains("SearXNG") &&
                                store.LoadProfiles().Single() == profile, "missing search address blocks saving without changing the profile");
                            sections.SelectedIndex = 2;
                            await LayoutAsync();
                            Check(!Field<Expander>("TaskPaths").IsVisible, "preset paths stay hidden until packaging is enabled");
                            ui.EnablePackaging = true;
                            await LayoutAsync();
                            Check(Field<Expander>("TaskPaths").IsEffectivelyVisible && !Field<Expander>("TaskPaths").IsExpanded,
                                "built-in desktop packaging needs no additional task paths");
                            sections.SelectedItem = Field<ListBoxItem>("AdvancedSection");
                            await LayoutAsync();
                            Field<Expander>("MemorySection").IsExpanded = true;
                            await LayoutAsync();
                            Check(!Field<TextBox>("MemoryInput").IsEffectivelyVisible, "unused memory directory is hidden");
                            Field<CheckBox>("AutoMemoryToggle").SetCurrentValue(CheckBox.IsCheckedProperty, true);
                            await LayoutAsync();
                            Check(Field<TextBox>("MemoryInput").IsEffectivelyVisible && !Field<TextBox>("SkillsInput").IsEffectivelyVisible &&
                                !Field<Grid>("ProfileActions").IsEnabled, "automatic memory reveals only its directory and protects unsaved edits");
                            Click(Field<Button>("BackButton"));
                            Check(settings.IsVisible && Field<Button>("DiscardButton").IsVisible, "leaving with changed permissions offers explicit discard");
                            Click(Field<Button>("DiscardButton"));
                            await LayoutAsync();
                            Check(!settings.IsVisible && !ui.EnablePackaging && !ui.EnableAutoMemory && !ui.EnableWebSearch &&
                                ui.EnableFiles && ui.EnableTerminal && ui.Input == "draft before settings" && ui.Status == "" &&
                                store.LoadProfiles().Single() == profile, "discard restores the original profile, permissions and draft");
                            Press(Key.B, KeyModifiers.Control);
                            Press(Key.OemComma, KeyModifiers.Control);
                            await LayoutAsync();
                            Check(settings.IsVisible && sections.SelectedIndex == 0, "Ctrl+, opens model settings with sidebar hidden");
                            Field<TextBox>("ModelInput").SetCurrentValue(TextBox.TextProperty, null);
                            Check(ui.NeedsSetup, "clearing a field is safe during live settings editing");
                            Field<TextBox>("ModelInput").SetCurrentValue(TextBox.TextProperty, profile.Model);
                            Field<TextBox>("KeyNameInput").SetCurrentValue(TextBox.TextProperty, "invalid-variable-name");
                            Click(Field<Button>("SaveSettingsButton"));
                            Check(settings.IsVisible && Field<TextBlock>("Feedback").Text!.Contains("环境变量") &&
                                store.LoadProfiles().Single() == profile, "invalid credentials keep the editor open");
                            Field<TextBox>("KeyNameInput").SetCurrentValue(TextBox.TextProperty, keyName);
                            Click(Field<Button>("SaveSettingsButton"));
                            await LayoutAsync();
                            Check(!settings.IsVisible && !ui.IsSidebarVisible && store.LoadProfiles().Single().Binding == profile.Binding,
                                "saving an unchanged profile preserves session binding and sidebar visibility");
                            Press(Key.B, KeyModifiers.Control);
                            Click(sidebarSettings);
                            var personalization = Field<ListBoxItem>("PersonalizationSection");
                            var advanced = Field<ListBoxItem>("AdvancedSection");
                            var instructions = Field<TextBox>("InstructionsInput");
                            var resetInstructions = Field<Button>("ResetInstructionsButton");
                            var management = Field<Expander>("ProfileManagement");
                            sections.SelectedItem = personalization;
                            await LayoutAsync();
                            Check(instructions.IsEffectivelyVisible && string.IsNullOrEmpty(instructions.Text) && instructions.PlaceholderText!.Contains("默认"),
                                "personalization offers a blank field with a localized hint");
                            Check(!resetInstructions.IsEffectivelyVisible && !Field<TextBlock>("EditingProfile").IsEffectivelyVisible,
                                "default instructions and a single profile need no reset or profile label");
                            Check(!settings.GetVisualDescendants().OfType<Control>().Any(c => c.IsEffectivelyVisible && c.Name is "ProfilePicker" or "ProfileNameInput"),
                                "personalization hides profile controls");
                            Check(ui.Instructions == profile.Instructions, "displaying the localized hint preserves the stored prompt");
                            const string preference = "请用中文回答。先给结论，再列出关键步骤。";
                            instructions.SetCurrentValue(TextBox.TextProperty, preference);
                            await LayoutAsync();
                            Check(resetInstructions.IsEffectivelyVisible && ui.Instructions == preference && store.LoadProfiles().Single() == profile,
                                "custom instructions are only a draft until saved");
                            Click(Field<Button>("SaveSettingsButton"));
                            Check(store.LoadProfiles().Single() == (profile with { Instructions = preference }),
                                "saving personalization only updates the instruction field");
                            Click(sidebarSettings);
                            sections.SelectedItem = personalization;
                            await LayoutAsync();
                            Check(instructions.Text == preference, "saved custom instructions are editable");
                            Click(resetInstructions);
                            Click(Field<Button>("BackButton"));
                            Click(Field<Button>("DiscardButton"));
                            Check(ui.Instructions == preference, "discard cancels a reset of custom instructions");
                            Click(sidebarSettings);
                            sections.SelectedItem = personalization;
                            Click(resetInstructions);
                            Click(Field<Button>("SaveSettingsButton"));
                            Check(!settings.IsVisible && store.LoadProfiles().Single().Binding == profile.Binding,
                                "resetting personalized instructions restores the original session binding");
                            Click(sidebarSettings);
                            sections.SelectedItem = advanced;
                            await LayoutAsync();
                            Check(!management.IsExpanded && !management.GetVisualDescendants().OfType<Button>().Any(b =>
                                b.IsEffectivelyVisible && b.Name is "NewProfileButton" or "DeleteButton"),
                                "multiple profile management is collapsed by default");
                            management.IsExpanded = true;
                            await LayoutAsync();
                            Check(Field<Button>("NewProfileButton").IsEffectivelyVisible && Field<Button>("DeleteButton").IsEffectivelyVisible &&
                                Field<ComboBox>("ProfilePicker").IsEffectivelyVisible && Field<TextBox>("ProfileNameInput").IsEffectivelyVisible,
                                "expanding multi-agent management exposes the existing profile controls");
                            Click(Field<Button>("NewProfileButton"));
                            Check(ui.Profiles.Count == 2 && ui.SelectedProfile?.Id != profile.Id && ui.NeedsSetup &&
                                !ui.EnableTerminal && !ui.EnableFiles && !ui.EnablePackaging && Field<TextBlock>("EditingProfile").IsEffectivelyVisible,
                                "adding a profile starts without permissions or connection credentials");
                            var added = ui.SelectedProfile!;
                            var picker = Field<ComboBox>("ProfilePicker");
                            picker.SetCurrentValue(ComboBox.SelectedItemProperty, profile);
                            await LayoutAsync();
                            Check(ui.SelectedProfile == profile && ui.EnableFiles && ui.EnableTerminal && !ui.NeedsSetup &&
                                Field<TextBlock>("EditingProfile").Text!.Contains(profile.Name), "switching profiles restores the selected connection and permissions");
                            picker.SetCurrentValue(ComboBox.SelectedItemProperty, added);
                            await LayoutAsync();
                            Check(ui.SelectedProfile == added && !ui.EnableFiles && !ui.EnableTerminal && ui.NeedsSetup,
                                "returning to the new profile does not copy permissions across profiles");
                            Click(Field<Button>("ConfirmDeleteButton"));
                            Check(ui.Profiles.Count == 1 && ui.SelectedProfile == profile && store.LoadProfiles().Single() == profile,
                                "deleting an unused profile restores the remaining profile");
                            Field<Expander>("CompactionSection").IsExpanded = true;
                            ui.EnableCompaction = true;
                            Field<TextBox>("OutputLimit").SetCurrentValue(TextBox.TextProperty, "99999");
                            Click(Field<Button>("SaveSettingsButton"));
                            Check(settings.IsVisible && Field<TextBlock>("Feedback").Text!.Contains("上下文") && store.LoadProfiles().Single() == profile,
                                "invalid token budgets cannot prevent a later chat from starting");
                            Click(Field<Button>("BackButton"));
                            Click(Field<Button>("DiscardButton"));
                            Check(!settings.IsVisible && ui.OutputTokens == profile.OutputTokens && !ui.EnableCompaction,
                                "discard after profile management restores the last persisted settings");
                            ui.Input = "";
                        }
                        await ui.InitializeOnStartupAsync();
                        Check(ui.IsConnected && ui.CanSend && ui.CanType && ui.CanEditSettings && ui.Sessions.Count == 0,
                            "startup initializes an editable conversation without creating empty history");
                        Check(ui.ModeText == "自动执行", "startup uses execute mode (shown as " + ui.ModeText + ")");
                        if (historyOrderOnly)
                        {
                            model.EnqueueText("first ordered reply");
                            ui.Input = "first ordered conversation";
                            await ui.SendCommand.ExecuteAsync(null);
                            var earlierSessionId = ui.SelectedSession!.Id;
                            model.EnqueueText("second turn reply");
                            ui.Input = "second turn question";
                            await ui.SendCommand.ExecuteAsync(null);
                            var savedConversation = store.Load(earlierSessionId);
                            Check(savedConversation.Messages is { Count: 4 } messages &&
                                messages[0].Text == "first ordered conversation" && messages[1].Text == "first ordered reply" &&
                                messages[2].Text == "second turn question" && messages[3].Text == "second turn reply",
                                "history persistence retains every user and assistant turn");
                            await ui.NewConversationCommand.ExecuteAsync(null);
                            model.EnqueueText("second ordered reply");
                            ui.Input = "second ordered conversation";
                            await ui.SendCommand.ExecuteAsync(null);
                            var historyOrderBeforeSwitch = ui.Sessions.Select(s => s.Id).ToArray();
                            var earlierSession = ui.Sessions.Single(s => s.Id == earlierSessionId);
                            ui.Input = "draft for second conversation";
                            ui.HistoryQuery = "TURN REPLY";
                            Check(ui.VisibleSessions.Single().Id == earlierSessionId && ui.Sessions.Count == 2,
                                "search matches message text locally without rewriting session history");
                            ui.HistoryQuery = "";
                            await ui.SwitchToSessionAsync(earlierSession);
                            await LayoutAsync();
                            CheckComposerAtBottom(view);
                            Check(ui.Input == "", "a draft is not copied into another session");
                            await ui.SwitchToSessionAsync(ui.Sessions.Single(s => s.Id != earlierSessionId));
                            Check(ui.Input == "draft for second conversation" &&
                                !store.Load(ui.SelectedSession!.Id).Transcript.Contains("draft for second conversation"),
                                "draft is restored in its original session without being sent or saved");
                            await ui.SwitchToSessionAsync(earlierSession);
                            Check(ui.SelectedSession?.Id == earlierSessionId && ui.Sessions.Select(s => s.Id).SequenceEqual(historyOrderBeforeSwitch),
                                "opening a history item does not reorder the history list");
                            Check(ui.ChatItems.Count == 4 && ui.ChatItems[0].Text == "first ordered conversation" &&
                                ui.ChatItems[1].Text == "first ordered reply" && ui.ChatItems[2].Text == "second turn question" &&
                                ui.ChatItems[3].Text == "second turn reply",
                                "restoring history displays every saved user and assistant turn");
                            var clock = DateTimeOffset.UtcNow;
                            var otherSession = ui.Sessions.Single(s => s.Id != earlierSessionId);
                            var longTitle = "这是很长的历史会话标题用于验证相对时间不会被挤掉";
                            store.Save(store.Load(earlierSessionId) with { Name = longTitle, Updated = clock.AddHours(-2), UnsafeToResume = true }, false);
                            store.Save(store.Load(otherSession.Id) with { Updated = clock.AddDays(-3) }, false);
                            ui.RefreshSessionsCommand.Execute(null);
                            ui.HistoryNow = clock;
                            await LayoutAsync();
                            Button SessionButton(Guid id) => view.GetVisualDescendants().OfType<Button>()
                                .Single(b => b.Classes.Contains("session-open") && b.DataContext is StoredConversation session && session.Id == id);
                            string? SessionTime(Guid id) => SessionButton(id).GetVisualDescendants().OfType<TextBlock>()
                                .Single(t => t.Classes.Contains("session-time")).Text;
                            Check(SessionTime(earlierSessionId) == "2小时前" && SessionTime(otherSession.Id) == "3天前",
                                "history rows render the stored update time separately in relative format");
                            var title = SessionButton(earlierSessionId).GetVisualDescendants().OfType<TextBlock>().Single(t => t.Text == longTitle);
                            var time = SessionButton(earlierSessionId).GetVisualDescendants().OfType<TextBlock>().Single(t => t.Classes.Contains("session-time"));
                            Check(title.TextTrimming == Avalonia.Media.TextTrimming.CharacterEllipsis && title.Bounds.Right <= time.Bounds.Left && time.Bounds.Width > 0,
                                "long history names are truncated without obscuring the relative time");
                            var button = SessionButton(earlierSessionId);
                            var row = button.GetVisualAncestors().OfType<Border>().First(b => b.Classes.Contains("session-row"));
                            var actions = row.GetVisualDescendants().OfType<Button>().Single(b => b.Classes.Contains("session-actions"));
                            Check(time.Opacity == 1 && actions.Opacity == 0 && !actions.IsHitTestVisible,
                                "history normally shows relative time rather than the actions button");
                            ((IPseudoClasses)row.Classes).Add(":pointerover");
                            await LayoutAsync();
                            Check(time.Opacity == 0 && actions.Opacity == 1 && actions.IsHitTestVisible,
                                "hover replaces relative time with the actions button");
                            var tip = ToolTip.GetTip(button) as StackPanel ?? throw new InvalidOperationException("History tooltip missing.");
                            ToolTip.SetIsOpen(button, true);
                            await LayoutAsync();
                            var tipTitle = tip.Children[0] as TextBlock;
                            var tipDetails = tip.Children[1] as StackPanel;
                            var tipTime = tipDetails?.Children.OfType<TextBlock>().SingleOrDefault();
                            Check(ToolTip.GetIsOpen(button) && ToolTip.GetPlacement(button) == PlacementMode.Right &&
                                tip.Children.Count == 2 && tipTitle?.Text == longTitle &&
                                tipTime?.Text == "更新于 " + clock.AddHours(-2).LocalDateTime.ToString("yyyy/MM/dd HH:mm:ss"),
                                "right-side history tooltip shows the full name and local update time only");
                            ToolTip.SetIsOpen(button, false);
                            actions.Flyout!.ShowAt(actions);
                            Check(actions.Flyout.IsOpen, "history actions menu opens on hover");
                            actions.Flyout.Hide();
                            ((IPseudoClasses)row.Classes).Remove(":pointerover");
                            await LayoutAsync();
                            Check(time.Opacity == 1 && actions.Opacity == 0 && !actions.IsHitTestVisible,
                                "relative time returns after leaving the history row");
                            Check(SessionButton(earlierSessionId).GetVisualDescendants().OfType<TextBlock>()
                                .Any(t => t.Text == "⚠" && t.IsVisible && ToolTip.GetTip(t)?.ToString() == "审批已失效"),
                                "history retains the expired-approval indicator");
                            ui.HistoryNow = clock.AddHours(1);
                            await LayoutAsync();
                            Check(SessionTime(earlierSessionId) == "3小时前" && store.Load(earlierSessionId).Updated == clock.AddHours(-2),
                                "clock refresh updates visible time without changing stored history");
                            Check(ui.Sessions.Select(s => s.Id).SequenceEqual(new[] { earlierSessionId, otherSession.Id }),
                                "relative time display preserves history ordering");
                            var timer = typeof(AgentView).GetField("_historyTimer", BindingFlags.NonPublic | BindingFlags.Instance)?.GetValue(view) as DispatcherTimer
                                ?? throw new InvalidOperationException("History timer was not created.");
                            Check(timer.IsEnabled, "history timer runs while the view is attached");
                            var ticked = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                            EventHandler onTick = (_, _) => ticked.TrySetResult();
                            timer.Tick += onTick;
                            timer.Interval = TimeSpan.FromMilliseconds(20);
                            await ticked.Task.WaitAsync(TimeSpan.FromSeconds(3), stop.Token);
                            timer.Tick -= onTick;
                            timer.Interval = TimeSpan.FromMinutes(1);
                            Check((DateTimeOffset.UtcNow - ui.HistoryNow).Duration() < TimeSpan.FromSeconds(3),
                                "history timer refreshes the clock from the current time");
                            window.Content = null;
                            Check(!timer.IsEnabled, "history timer stops when the view is detached");
                            window.Content = view;
                            Check(timer.IsEnabled, "history timer restarts when the view is reattached");
                            completion.TrySetResult();
                            return;
                        }
                        ui.Model = "";
                        ui.Input = "unsent draft";
                        var beforeSetup = model.Requests.Count;
                        await ui.SendCommand.ExecuteAsync(null);
                        Check(!ui.IsConnected && ui.NeedsSetup && ui.Input == "unsent draft" && model.Requests.Count == beforeSetup,
                            "missing setup preserves the draft without opening a session or submitting anything");
                        ui.Model = "startup-selected-model";
                        await ui.InitializeOnStartupAsync();
                        ui.Input = "";
                        ui.Model = "updated-before-first-send";
                        Check(view.FindControl<Button>("NewConversationButton")!.IsEnabled,
                            "new-conversation button remains clickable in an untouched workspace");
                        await ui.NewConversationCommand.ExecuteAsync(null);
                        Check(ui.IsConnected && ui.ChatItems.Count == 0 && ui.Sessions.Count == 0,
                            "new-conversation command leaves an untouched workspace unchanged");
                        ui.Input = "hello chat";
                        model.EnqueueText("hello ", "stream");
                        await ui.SendCommand.ExecuteAsync(null);
                        Check(ui.ChatItems.Count(c => c.Role == "user") == 1 && ui.ChatItems.Single(c => c.Role == "assistant").Text == "hello stream",
                            "stream updates a single assistant message");
                        Check(store.Search("", profile.Id).Single().Name == "hello chat",
                            "first prompt becomes the persisted history title");
                        Check(ui.Sessions.Single().Binding == ui.Profiles.Single().Binding,
                            "profile edits in the startup blank conversation apply before its first request");
                        Check(ui.CanEditSettings, "agent settings remain editable after the first interaction");
                        await LayoutAsync();
                        CheckComposerAtBottom(view);
                        Check(!ui.CanSubmit && ui.ActivityText == "" && ui.Status == "" && !view.FindControl<Button>("SendButton")!.IsEnabled,
                            "no duplicate status after a reply and blank input cannot be sent");
                        Press(Key.Up);
                        Check(ui.Input == "hello chat", "up recalls the last user message into an empty composer");
                        ui.Input = "keep my edits";
                        Press(Key.Up);
                        Check(ui.Input == "keep my edits", "up does not overwrite a draft");
                        ui.Input = "";
                        await CheckModelMenuAsync(view, ui, profile, store, keyName, LayoutAsync, ct);
                        var updatedBinding = ui.Profiles.Single().Binding;
                        ui.Input = "two tools";
                        await OpenApprovalMenuAsync("Ask");
                        await ChooseApprovalAsync("Assisted", ToolApprovalMode.Assisted, "帮我批准");
                        Check(ui.Input == "two tools" && ui.IsChatEmpty, "changing modes preserves draft and creates no messages");
                        await OpenApprovalMenuAsync("Assisted");
                        approvalButton.Flyout!.Hide();
                        await ui.NewConversationCommand.ExecuteAsync(null);
                        Check(ui.AsksForApproval && ui.Input == "two tools", "new chat clears preselected access even before the first prompt");
                        await OpenApprovalMenuAsync("Ask");
                        await ChooseApprovalAsync("Assisted", ToolApprovalMode.Assisted, "帮我批准");
                        model.EnqueueTools(("write_workspace_file", new { path = "chat-once.txt", content = "once" }),
                            ("write_workspace_file", new { path = "chat-denied.txt", content = "denied" }));
                        await ui.SendCommand.ExecuteAsync(null);
                        Check(ui.Sessions.Single(s => s.Name == "two tools").Binding == updatedBinding,
                            "new conversations use profile changes saved after prior interaction");
                        var cards = ui.ChatItems.Where(c => c.IsPendingApproval).ToArray();
                        var once = cards.Single(c => c.Text.Contains("chat-once.txt"));
                        await LayoutAsync();
                        await OpenApprovalMenuAsync("Assisted");
                        await ChooseApprovalAsync("Full", ToolApprovalMode.Full, "完全访问权限");
                        Check(ui.HasApproval && cards.All(c => c.IsPendingApproval) && !File.Exists(Path.Combine(root, "chat-once.txt")),
                            "mode selection cannot authorize existing approval cards");
                        await OpenApprovalMenuAsync("Full");
                        await ChooseApprovalAsync("Ask", ToolApprovalMode.Ask, "请求批准");
                        Check(once.ActionTitle == "写入文件" && once.Preview == "chat-once.txt" &&
                            view.GetVisualDescendants().OfType<Border>().Count(b => b.Classes.Contains("tool") && b.IsEffectivelyVisible) == 2,
                            "pending operations show their target with independent approval cards");
                        var denied = cards.Single(c => c.Text.Contains("chat-denied.txt"));
                        var choosing = ui.AllowOnceCommand.ExecuteAsync(once);
                        Check(!once.IsPendingApproval && denied.IsPendingApproval, "chosen card collapses immediately without dismissing other requests");
                        await choosing;
                        model.EnqueueText("batch completed");
                        await ui.DenyToolCommand.ExecuteAsync(denied);
                        Check(!ui.ChatItems.Any(c => c.IsPendingApproval) && File.ReadAllText(Path.Combine(root, "chat-once.txt")) == "once" &&
                            !File.Exists(Path.Combine(root, "chat-denied.txt")), "collapsed cards preserve independent allow and deny decisions");
                        var requests = model.Requests.Count;
                        await LayoutAsync();
                        Check(!once.IsGrouped && denied.IsGrouped && once.DecisionSummary.Contains("已拒绝") &&
                            once.DecisionDetails.Contains("chat-once.txt") && once.DecisionDetails.Contains("chat-denied.txt"),
                            "a batch collapses to one row and preserves each decision");
                        var markdown = "## 示例\n正文 **说明**\n```powershell\nGet-Content app.json\n```\n- 完成";
                        ui.ChatItems.Last().Text = markdown;
                        await LayoutAsync();
                        Check(ui.ChatItems.Last().ReplyBlocks!.Single(b => b.IsCode).Text == "Get-Content app.json\n" &&
                            view.GetVisualDescendants().OfType<Button>().Any(b => b.Content?.ToString() == "复制代码" && b.IsEffectivelyVisible) &&
                            ReplyBlock.Split("前文\n```\na").Single().Text == "前文\n```\na",
                            "fenced code has a separate copy target and unfinished fences retain their original text");
                        ui.ChatItems.Last().Text = "batch completed";
                        await ui.AllowOnceCommand.ExecuteAsync(once);
                        Check(model.Requests.Count == requests, "resolved card cannot replay authorization");

                        model.EnqueueTools(("write_workspace_file", new { path = "chat-session-a.txt", content = "a" }),
                            ("write_workspace_file", new { path = "chat-session-b.txt", content = "b" }));
                        ui.Input = "allow session";
                        await ui.SendCommand.ExecuteAsync(null);
                        model.EnqueueText("session granted");
                        choosing = ui.AllowSessionCommand.ExecuteAsync(ui.ChatItems.First(c => c.IsPendingApproval));
                        Check(!ui.ChatItems.Any(c => c.IsPendingApproval), "session choice immediately collapses all current cards");
                        await choosing;
                        Check(ui.SessionApprovalEnabled && File.Exists(Path.Combine(root, "chat-session-b.txt")), "chat session action grants the live session");
                        await OpenApprovalMenuAsync("Full");
                        await ChooseApprovalAsync("Ask", ToolApprovalMode.Ask, "请求批准");

                        model.EnqueueText(string.Join("\n", Enumerable.Repeat("scroll-content", 100)));
                        ui.Input = "long reply";
                        await ui.SendCommand.ExecuteAsync(null);
                        await LayoutAsync();
                        var scroll = view.FindControl<ScrollViewer>("ChatScroll")!;
                        Check(scroll.Extent.Height > scroll.Viewport.Height && scroll.Extent.Height - scroll.Viewport.Height - scroll.Offset.Y <= 32,
                            "new messages automatically scroll to the bottom");
                        scroll.Offset = new Vector(0, 0);
                        await LayoutAsync();
                        var last = ui.ChatItems.Last(c => c.Role == "assistant");
                        last.Text += "\nstream continued while reading history";
                        await LayoutAsync();
                        Check(scroll.Offset.Y == 0 && view.FindControl<Button>("JumpToLatest")!.IsVisible, "streaming does not pull a reader away from history");
                        view.FindControl<Button>("JumpToLatest")!.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                        await LayoutAsync();
                        Check(scroll.Extent.Height - scroll.Viewport.Height - scroll.Offset.Y <= 32, "latest-message button resumes following");

                        var input = view.FindControl<TextBox>("ChatInput")!;
                        var requestsBeforeNewline = model.Requests.Count;
                        var shiftEnter = new KeyEventArgs { RoutedEvent = InputElement.KeyDownEvent, Key = Key.Enter, KeyModifiers = KeyModifiers.Shift };
                        input.RaiseEvent(shiftEnter);
                        Check(input.Text?.Contains('\n') == true && model.Requests.Count == requestsBeforeNewline, "Shift Enter inserts a newline without sending");
                        ui.Input = "keyboard-send";
                        model.EnqueueText("keyboard reply");
                        input.RaiseEvent(new KeyEventArgs { RoutedEvent = InputElement.KeyDownEvent, Key = Key.Enter });
                        await ui.SendCommand.ExecutionTask!;
                        Check(ui.ChatItems.Any(c => c.IsUser && c.Text == "keyboard-send"), "Enter sends from the composer");

                        ui.Input = "split credential";
                        model.EnqueueText("local-", "test-key");
                        await ui.SendCommand.ExecuteAsync(null);
                        Check(!ui.ChatItems.Last().Text.Contains("local-test-key"), "message rendering redacts credentials spanning stream chunks");
                        var saved = store.Load(ui.SelectedSession!.Id);
                        var current = typeof(AgentWorkspaceViewModel).GetField("_current", BindingFlags.NonPublic | BindingFlags.Instance)?.GetValue(ui) as StoredConversation;
                        Check(current?.Id == saved.Id,
                            $"selected history points to the live conversation (selected {saved.Id}; current {current?.Id})");
                        Check(saved.Messages?.Count == ui.ChatItems.Count,
                            $"latest cache includes all visible messages (cache {saved.Messages?.Count}; visible {ui.ChatItems.Count}; status: {ui.Status})");
                        Check(saved.Messages is not null && !JsonSerializer.Serialize(saved.Messages).Contains("local-test-key"), "structured history is persisted and redacted");
                        await OpenApprovalMenuAsync("Ask");
                        await ChooseApprovalAsync("Assisted", ToolApprovalMode.Assisted, "帮我批准");
                        await ui.DisconnectCommand.ExecuteAsync(null);
                        ui.SelectedSession = ui.Sessions.Single(s => s.Id == saved.Id);
                        await ui.RestoreSessionCommand.ExecuteAsync(null);
                        Check(ui.ChatItems.Count == saved.Messages!.Count && !ui.ChatItems.Any(c => c.IsPendingApproval) && ui.AsksForApproval,
                            "message history restores without actionable approval cards or session grants");
                        Check(ui.ChatItems.Any(c => c.IsGrouped) && ui.ChatItems.Any(c => c.DecisionSummary.Contains("已拒绝")),
                            "restored decisions remain compact and non-actionable");

                        ui.Input = "cancel pending";
                        model.EnqueueTool("write_workspace_file", new { path = "chat-cancelled.txt", content = "blocked" });
                        await ui.SendCommand.ExecuteAsync(null);
                        ui.CancelCommand.Execute(null);
                        Check(!ui.ChatItems.Any(c => c.IsPendingApproval) && !File.Exists(Path.Combine(root, "chat-cancelled.txt")), "cancellation collapses pending cards without execution");
                        Check(ui.CanSend, "send remains enabled after stopping a pending tool request");
                        model.EnqueueText("continued after stop");
                        ui.Input = "continue after stop";
                        await ui.SendCommand.ExecuteAsync(null);
                        Check(ui.CanSend && ui.ChatItems.Last(c => c.Role == "assistant").Text.Contains("continued after stop"),
                            "a stopped conversation accepts and completes the next message");

                        var terminalStarted = Path.Combine(root, "chat-terminal-started");
                        var terminalFinished = Path.Combine(root, "chat-terminal-finished");
                        model.EnqueueTool("run_terminal", new { command = $"Set-Content '{terminalStarted}' 'started'; Start-Sleep -Seconds 30; Set-Content '{terminalFinished}' 'finished'" });
                        ui.Input = "start a cancellable terminal task";
                        await ui.SendCommand.ExecuteAsync(null);
                        var terminalCard = ui.ChatItems.Single(c => c.IsPendingApproval);
                        var terminalRun = ui.AllowOnceCommand.ExecuteAsync(terminalCard);
                        await WaitForFileAsync(terminalStarted, stop.Token);
                        Check(ui.IsBusy && !ui.CanSend, "send is disabled while the approved task is running");
                        ui.CancelCommand.Execute(null);
                        await terminalRun;
                        Check(!ui.IsBusy && ui.CanSend && !File.Exists(terminalFinished),
                            "send is re-enabled after stopping a running task");
                        model.EnqueueText("continued after active stop");
                        ui.Input = "continue after active stop";
                        await ui.SendCommand.ExecuteAsync(null);
                        Check(ui.CanSend && ui.ChatItems.Last(c => c.Role == "assistant").Text.Contains("continued after active stop"),
                            "an actively stopped conversation accepts the next message");
                        var activeSessionId = ui.SelectedSession?.Id ?? throw new InvalidOperationException("Active history was not selected.");
                        foreach (var oldSession in store.Search("", profile.Id).Where(s => s.Id != activeSessionId))
                            store.Delete(oldSession.Id);
                        ui.RefreshSessionsCommand.Execute(null);
                        Check(ui.Sessions.Count == 1 && ui.Sessions[0].Id == activeSessionId,
                            "the current conversation is the final history entry");
                        Check(await ui.DeleteSessionAsync(ui.Sessions[0]) && ui.IsConnected && ui.CanSend &&
                            ui.ChatItems.Count == 0 && ui.Sessions.Count == 0,
                            "deleting the final active history saves and removes it, then opens a blank conversation");
                        Check(await ui.CloseAsync(), "chat window closes and persists safely");
                        ui = null;
                        completion.TrySetResult();
                    }
                    catch (Exception ex) { completion.TrySetException(ex); }
                    finally
                    {
                        if (ui is not null) await ui.CloseAsync();
                        window?.Close();
                        stop.Cancel();
                    }
                });
                Dispatcher.UIThread.MainLoop(stop.Token);
            }
            catch (Exception ex) { completion.TrySetException(ex); }
        });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        await completion.Task.WaitAsync(ct);
        thread.Join();
        Console.WriteLine("PASS: live chat cards, streaming, scrolling, keyboard, cancellation and structured history");
    }

    static async Task CheckSessionApprovalAsync(FakeModel model, ConcurrentQueue<string> output, string root, string keyName, CancellationToken ct)
    {
        var profile = new AgentProfile { Name = "Session approval", Endpoint = model.Endpoint, Model = "fake-model", KeyEnvironmentVariable = keyName,
            WorkspaceRoot = root, Files = true };
        HarnessSettings Settings() => new(profile.Endpoint, profile.Model, profile.KeyEnvironmentVariable, "", profile);
        using (var picker = new HarnessWorkspace(Settings(), output.Enqueue))
        {
            await picker.InitializeAsync(ct);
            Check(picker.ApprovalMode == ToolApprovalMode.Ask, "explicit approval is the default for new conversations");
            picker.SetApprovalMode(ToolApprovalMode.Assisted);
            await File.WriteAllTextAsync(Path.Combine(root, "assisted.txt"), "allowed-read", ct);
            model.EnqueueTool("read_workspace_file", new { path = "assisted.txt" });
            model.EnqueueText("read complete");
            var read = await picker.SendAsync("read file", cancellationToken: ct);
            Check(read.Approvals.Count == 0 && model.Requests.Last().Contains("allowed-read") && !picker.ApproveForSession,
                "assisted mode authorizes read-only workspace access without full approval");
            model.EnqueueTools(("read_workspace_file", new { path = "assisted.txt" }),
                ("write_workspace_file", new { path = "mixed.txt", content = "blocked" }));
            var mixed = await picker.SendAsync("mixed batch", cancellationToken: ct);
            Check(mixed.Approvals.Count == 2 && !File.Exists(Path.Combine(root, "mixed.txt")),
                "a mixed batch still requires approval for each request");
            picker.SetApprovalMode(ToolApprovalMode.Full);
            Check(picker.State == HarnessState.AwaitingApproval && picker.PendingApprovals.Count == 2,
                "changing mode does not retroactively grant pending requests");
            await picker.DecideAsync(mixed.Approvals[0].Id, false, cancellationToken: ct);
            model.EnqueueText("denied");
            await picker.DecideAsync(mixed.Approvals[1].Id, false, cancellationToken: ct);
            model.EnqueueTool("write_workspace_file", new { path = "picker-full.txt", content = "approved" });
            model.EnqueueText("written");
            var full = await picker.SendAsync("write approved", cancellationToken: ct);
            Check(full.Approvals.Count == 0 && File.Exists(Path.Combine(root, "picker-full.txt")) && !File.Exists(Path.Combine(root, "mixed.txt")),
                "full approval applies only to future requests and respects prior denial");
            picker.SetApprovalMode(ToolApprovalMode.Assisted);
            picker.Cancel();
            Check(picker.ApprovalMode == ToolApprovalMode.Ask, "cancellation clears assisted mode");
        }
        StoredConversation stored;
        using (var workspace = new HarnessWorkspace(Settings(), output.Enqueue))
        {
            await workspace.InitializeAsync(ct);
            model.EnqueueTool("write_workspace_file", new { path = "session-once.txt", content = "once" });
            var approval = (await workspace.SendAsync("write once", cancellationToken: ct)).Approvals.Single();
            using (var request = JsonDocument.Parse(model.Requests.Last()))
            {
                var messages = request.RootElement.GetProperty("messages").EnumerateArray();
                Check(messages.Any(m => m.GetProperty("role").GetString() == "system" &&
                    m.GetProperty("content").ToString().Contains("区分已确认事实与猜测")),
                    "general troubleshooting guidance is sent even without packaging enabled");
            }
            model.EnqueueText("once done");
            await workspace.DecideAsync(approval.Id, true, cancellationToken: ct);
            Check(!workspace.ApproveForSession && File.ReadAllText(Path.Combine(root, "session-once.txt")) == "once", "single approval does not grant session access");

            model.EnqueueTools(
                ("write_workspace_file", new { path = "session-denied.txt", content = "denied" }),
                ("write_workspace_file", new { path = "session-first.txt", content = "first" }),
                ("write_workspace_file", new { path = "session-batch.txt", content = "batch" }));
            var batch = (await workspace.SendAsync("write batch", cancellationToken: ct)).Approvals;
            var denied = batch.Single(a => a.Details.Contains("session-denied.txt"));
            var remaining = await workspace.DecideAsync(denied.Id, false, cancellationToken: ct);
            approval = remaining.Approvals.Single(a => a.Details.Contains("session-first.txt"));
            model.EnqueueText("session enabled");
            await workspace.ApproveSessionAsync(approval.Id, cancellationToken: ct);
            Check(workspace.ApproveForSession && File.ReadAllText(Path.Combine(root, "session-first.txt")) == "first" &&
                File.ReadAllText(Path.Combine(root, "session-batch.txt")) == "batch" && !File.Exists(Path.Combine(root, "session-denied.txt")),
                "session approval executes all remaining requests without overriding prior denial");

            model.EnqueueTool("write_workspace_file", new { path = "session-next.txt", content = "session-native-payload-438" });
            model.EnqueueText("automatic write complete");
            var automatic = await workspace.SendAsync("write again", cancellationToken: ct);
            Check(automatic.Approvals.Count == 0 && File.ReadAllText(Path.Combine(root, "session-next.txt")) == "session-native-payload-438", "future request automatically approved in same session");

            using (var schema = JsonDocument.Parse(model.Requests.Last()))
            {
                var nativeRead = schema.RootElement.GetProperty("tools").EnumerateArray().Single(t =>
                    t.GetProperty("function").GetProperty("name").GetString() == "file_access_read").GetProperty("function").GetProperty("parameters");
                var nativeArgs = nativeRead.GetProperty("properties").EnumerateObject().ToDictionary(p => p.Name, _ => "session-next.txt");
                model.EnqueueTool("file_access_read", nativeArgs);
                model.EnqueueText("native automatically read");
                var result = await workspace.SendAsync("read with native tool", cancellationToken: ct);
                using var request = JsonDocument.Parse(model.Requests.Last());
                Check(result.Approvals.Count == 0 && request.RootElement.GetProperty("messages").EnumerateArray().Any(m =>
                    m.GetProperty("role").GetString() == "tool" && m.GetRawText().Contains("session-native-payload-438")), "session approval covers native file access");
            }

            stored = new StoredConversation { ProfileId = profile.Id, Binding = profile.Binding, ProfileSnapshot = profile,
                Session = await workspace.SerializeAsync(ct) };
            workspace.RevokeSessionApproval();
            model.EnqueueTool("write_workspace_file", new { path = "session-revoked.txt", content = "blocked" });
            approval = (await workspace.SendAsync("after revoke", cancellationToken: ct)).Approvals.Single();
            Check(!workspace.ApproveForSession && !File.Exists(Path.Combine(root, "session-revoked.txt")), "revocation restores approval requirement");
            model.EnqueueText("denied");
            await workspace.DecideAsync(approval.Id, false, cancellationToken: ct);
            Check(!File.Exists(Path.Combine(root, "session-revoked.txt")), "rejected request is not executed");
        }
        using (var restored = new HarnessWorkspace(Settings(), output.Enqueue))
        {
            await restored.RestoreAsync(stored, profile, ct);
            model.EnqueueTool("write_workspace_file", new { path = "session-restored.txt", content = "blocked" });
            var approval = (await restored.SendAsync("after restore", cancellationToken: ct)).Approvals.Single();
            Check(!restored.ApproveForSession && !File.Exists(Path.Combine(root, "session-restored.txt")), "session approval is not restored from history");
            model.EnqueueText("denied after restore");
            await restored.DecideAsync(approval.Id, false, cancellationToken: ct);
        }
        using (var fresh = new HarnessWorkspace(Settings(), output.Enqueue))
        {
            await fresh.InitializeAsync(ct);
            model.EnqueueTool("write_workspace_file", new { path = "session-fresh.txt", content = "blocked" });
            var approval = (await fresh.SendAsync("new session", cancellationToken: ct)).Approvals.Single();
            Check(!fresh.ApproveForSession && !File.Exists(Path.Combine(root, "session-fresh.txt")), "new session requires approval");
            model.EnqueueText("denied in new session");
            await fresh.DecideAsync(approval.Id, false, cancellationToken: ct);
        }
        using (var bounded = new HarnessWorkspace(Settings(), output.Enqueue))
        {
            await bounded.InitializeAsync(ct);
            model.EnqueueTool("write_workspace_file", new { path = "session-boundary.txt", content = "ok" });
            var approval = (await bounded.SendAsync("enable approval", cancellationToken: ct)).Approvals.Single();
            model.EnqueueText("enabled");
            await bounded.ApproveSessionAsync(approval.Id, cancellationToken: ct);
            var escapeName = Path.GetFileName(root) + "-escape.txt";
            model.EnqueueTool("write_workspace_file", new { path = "../" + escapeName, content = "blocked" });
            try { await bounded.SendAsync("escape", cancellationToken: ct); throw new Exception("FAIL: session authorization bypassed workspace boundary"); }
            catch (UnauthorizedAccessException) { }
            Check(!bounded.ApproveForSession && !File.Exists(Path.Combine(Path.GetDirectoryName(root)!, escapeName)), "boundary failure revokes session approval");
        }
        using (var reset = new HarnessWorkspace(Settings(), output.Enqueue))
        {
            await reset.InitializeAsync(ct);
            model.EnqueueTool("write_workspace_file", new { path = "session-reset-start.txt", content = "ok" });
            var approval = (await reset.SendAsync("enable approval", cancellationToken: ct)).Approvals.Single();
            model.EnqueueText("enabled");
            await reset.ApproveSessionAsync(approval.Id, cancellationToken: ct);
            await reset.ResetAsync(ct);
            model.EnqueueTool("write_workspace_file", new { path = "session-reset-after.txt", content = "blocked" });
            approval = (await reset.SendAsync("after reset", cancellationToken: ct)).Approvals.Single();
            Check(!reset.ApproveForSession && !File.Exists(Path.Combine(root, "session-reset-after.txt")), "reset clears session approval");
            reset.Cancel();
        }

        var skillRoot = Path.Combine(root, "session-skills", "sample");
        Directory.CreateDirectory(skillRoot);
        await File.WriteAllTextAsync(Path.Combine(skillRoot, "SKILL.md"), "---\nname: sample\ndescription: session skill\n---\nsession-skill-body-684", ct);
        await File.WriteAllTextAsync(Path.Combine(skillRoot, "guide.md"), "session-skill-resource-684", ct);
        var skillProfile = profile with { AutoSkills = true, SkillsDirectory = "session-skills" };
        using (var skills = new HarnessWorkspace(new HarnessSettings(skillProfile.Endpoint, skillProfile.Model, skillProfile.KeyEnvironmentVariable, "", skillProfile), output.Enqueue))
        {
            await skills.InitializeAsync(ct);
            model.EnqueueText("skills ready");
            await skills.SendAsync("discover skills", cancellationToken: ct);
            Dictionary<string, object> SkillArgs(string name)
            {
                using var schema = JsonDocument.Parse(model.Requests.Last());
                var properties = schema.RootElement.GetProperty("tools").EnumerateArray().Single(t =>
                    t.GetProperty("function").GetProperty("name").GetString() == name).GetProperty("function").GetProperty("parameters").GetProperty("properties");
                return properties.EnumerateObject().ToDictionary(p => p.Name, p => (object)(p.Name.Contains("resource", StringComparison.OrdinalIgnoreCase) ? "guide.md" : "sample"));
            }
            var loadArgs = SkillArgs("load_skill");
            var resourceArgs = SkillArgs("read_skill_resource");
            model.EnqueueTool("load_skill", loadArgs);
            var approval = (await skills.SendAsync("load skill", cancellationToken: ct)).Approvals.Single();
            model.EnqueueText("skill loaded");
            await skills.ApproveSessionAsync(approval.Id, cancellationToken: ct);
            model.EnqueueTool("read_skill_resource", resourceArgs);
            model.EnqueueText("resource read");
            var result = await skills.SendAsync("read skill resource", cancellationToken: ct);
            using var request = JsonDocument.Parse(model.Requests.Last());
            Check(result.Approvals.Count == 0 && request.RootElement.GetProperty("messages").EnumerateArray().Any(m =>
                m.GetProperty("role").GetString() == "tool" && m.GetRawText().Contains("session-skill-resource-684")), "session approval covers guarded native skills");
            skills.Cancel();
            Check(!skills.ApproveForSession, "cancellation clears session approval");
        }
        using (var looping = new HarnessWorkspace(Settings(), output.Enqueue))
        {
            await looping.InitializeAsync(ct);
            model.EnqueueTool("write_workspace_file", new { path = "auto-loop-0.txt", content = "0" });
            var approval = (await looping.SendAsync("start a long tool sequence", cancellationToken: ct)).Approvals.Single();
            for (var i = 1; i <= 9; i++)
                model.EnqueueTool("write_workspace_file", new { path = $"auto-loop-{i}.txt", content = i.ToString() });
            var limitText = new ConcurrentQueue<string>();
            var result = await looping.ApproveSessionAsync(approval.Id, limitText.Enqueue, ct);
            Check(result.Approvals.Single().Details.Contains("auto-loop-9.txt") && !looping.ApproveForSession &&
                Enumerable.Range(0, 9).All(i => File.Exists(Path.Combine(root, $"auto-loop-{i}.txt"))) &&
                !File.Exists(Path.Combine(root, "auto-loop-9.txt")) && string.Concat(limitText).Contains("8 次上限"),
                "session auto-approval stops after eight tool calls and requests individual approval");
            looping.Cancel();
        }
        Console.WriteLine("PASS: session and one-time approvals, revocation, isolation, boundaries and native tools");
    }

    static async Task CheckTerminalLoopAsync(FakeModel model, ConcurrentQueue<string> output, string root, string keyName, CancellationToken ct)
    {
        var profile = new AgentProfile { Name = "Terminal loop", Endpoint = model.Endpoint, Model = "fake-model",
            KeyEnvironmentVariable = keyName, WorkspaceRoot = root, Terminal = true, Files = true };
        HarnessSettings Settings() => new(profile.Endpoint, profile.Model, profile.KeyEnvironmentVariable, root, profile);
        const string repeat = "Add-Content -LiteralPath 'loop-repeat.txt' -Value 'executed'";
        using (var workspace = new HarnessWorkspace(Settings(), output.Enqueue))
        {
            await workspace.InitializeAsync(ct);
            model.EnqueueTool("run_terminal", new { command = repeat });
            var approval = (await workspace.SendAsync("start repeated command", cancellationToken: ct)).Approvals.Single();
            model.EnqueueTool("run_terminal", new { command = "  " + repeat + "  " });
            var notices = new ConcurrentQueue<string>();
            var paused = await workspace.ApproveSessionAsync(approval.Id, notices.Enqueue, ct);
            Check(paused.Approvals.Count == 1 && !workspace.ApproveForSession &&
                File.ReadAllLines(Path.Combine(root, "loop-repeat.txt")).Length == 1 && string.Concat(notices).Contains("暂停自动执行"),
                "duplicate terminal command pauses before execution, including the initial manually approved call");

            model.EnqueueTool("run_terminal", new { command = repeat });
            var pausedAgain = await workspace.ApproveSessionAsync(paused.Approvals.Single().Id, cancellationToken: ct);
            Check(pausedAgain.Approvals.Count == 1 && !workspace.ApproveForSession &&
                File.ReadAllLines(Path.Combine(root, "loop-repeat.txt")).Length == 2,
                "explicit approval executes once but does not permit another duplicate across approval resumption");
            model.EnqueueText("repeated execution approved");
            await workspace.DecideAsync(pausedAgain.Approvals.Single().Id, true, cancellationToken: ct);
            Check(File.ReadAllLines(Path.Combine(root, "loop-repeat.txt")).Length == 3, "one-time approval permits the requested repeat");

            model.EnqueueTool("run_terminal", new { command = repeat });
            approval = (await workspace.SendAsync("new user request", cancellationToken: ct)).Approvals.Single();
            model.EnqueueText("session enabled again");
            await workspace.ApproveSessionAsync(approval.Id, cancellationToken: ct);
            model.EnqueueTool("run_terminal", new { command = repeat });
            model.EnqueueText("new turn completed");
            var fresh = await workspace.SendAsync("another user request", cancellationToken: ct);
            Check(fresh.Approvals.Count == 0 && File.ReadAllLines(Path.Combine(root, "loop-repeat.txt")).Length == 5,
                "a new user turn resets duplicate detection");
        }
        using (var workspace = new HarnessWorkspace(Settings(), output.Enqueue))
        {
            await workspace.InitializeAsync(ct);
            model.EnqueueTool("write_workspace_file", new { path = "loop-enable.txt", content = "enabled" });
            var approval = (await workspace.SendAsync("enable approval", cancellationToken: ct)).Approvals.Single();
            model.EnqueueText("enabled");
            await workspace.ApproveSessionAsync(approval.Id, cancellationToken: ct);
            const string batch = "Add-Content -LiteralPath 'loop-batch.txt' -Value 'executed'";
            model.EnqueueTools(("run_terminal", new { command = batch }), ("run_terminal", new { command = batch }));
            var pending = await workspace.SendAsync("duplicate batch", cancellationToken: ct);
            Check(pending.Approvals.Count == 2 && !workspace.ApproveForSession && !File.Exists(Path.Combine(root, "loop-batch.txt")),
                "duplicate commands in a single batch are not automatically executed");
            var remaining = await workspace.DecideAsync(pending.Approvals[0].Id, true, cancellationToken: ct);
            model.EnqueueText("batch resolved");
            await workspace.DecideAsync(remaining.Approvals.Single().Id, false, cancellationToken: ct);
            Check(File.ReadAllLines(Path.Combine(root, "loop-batch.txt")).Length == 1, "batch decisions execute only the approved command");
        }
        using (var workspace = new HarnessWorkspace(Settings(), output.Enqueue))
        {
            await workspace.InitializeAsync(ct);
            model.EnqueueTool("run_terminal", new { command = "Write-Output 'same-result'" });
            var approval = (await workspace.SendAsync("repeated result", cancellationToken: ct)).Approvals.Single();
            model.EnqueueTool("run_terminal", new { command = "Write-Output ('same-' + 'result')" });
            model.EnqueueTool("run_terminal", new { command = "Set-Content -LiteralPath 'loop-result.txt' -Value 'executed'" });
            var pending = await workspace.ApproveSessionAsync(approval.Id, cancellationToken: ct);
            Check(pending.Approvals.Count == 1 && !workspace.ApproveForSession && !File.Exists(Path.Combine(root, "loop-result.txt")),
                "two identical nonempty results stop the next terminal command even when commands differ");
            model.EnqueueText("stopped");
            await workspace.DecideAsync(pending.Approvals.Single().Id, false, cancellationToken: ct);
        }
        using (var workspace = new HarnessWorkspace(Settings(), output.Enqueue))
        {
            await workspace.InitializeAsync(ct);
            model.EnqueueTool("run_terminal", new { command = "Write-Output 'first-result'" });
            var approval = (await workspace.SendAsync("different results", cancellationToken: ct)).Approvals.Single();
            model.EnqueueTool("run_terminal", new { command = "Write-Output 'second-result'" });
            model.EnqueueTool("run_terminal", new { command = "Set-Content -LiteralPath 'loop-distinct.txt' -Value 'executed'" });
            model.EnqueueText("different commands completed");
            var result = await workspace.ApproveSessionAsync(approval.Id, cancellationToken: ct);
            Check(result.Approvals.Count == 0 && File.Exists(Path.Combine(root, "loop-distinct.txt")),
                "distinct commands with different results continue normally");
        }
        using (var workspace = new HarnessWorkspace(Settings(), output.Enqueue))
        {
            await workspace.InitializeAsync(ct);
            model.EnqueueTool("run_terminal", new { command = "exit 7" });
            var approval = (await workspace.SendAsync("repeated failure", cancellationToken: ct)).Approvals.Single();
            model.EnqueueTool("run_terminal", new { command = "exit (3 + 4)" });
            model.EnqueueTool("run_terminal", new { command = "Set-Content -LiteralPath 'loop-failure.txt' -Value 'executed'" });
            var pending = await workspace.ApproveSessionAsync(approval.Id, cancellationToken: ct);
            Check(pending.Approvals.Count == 1 && !File.Exists(Path.Combine(root, "loop-failure.txt")),
                "identical nonzero exit codes without output stop the next terminal command");
            model.EnqueueText("failure stopped");
            await workspace.DecideAsync(pending.Approvals.Single().Id, false, cancellationToken: ct);
        }
        using (var workspace = new HarnessWorkspace(Settings(), output.Enqueue))
        {
            await workspace.InitializeAsync(ct);
            model.EnqueueTool("run_terminal", new { command = "Set-Content -LiteralPath 'loop-empty-1.txt' -Value '1'" });
            var approval = (await workspace.SendAsync("silent commands", cancellationToken: ct)).Approvals.Single();
            model.EnqueueTool("run_terminal", new { command = "Set-Content -LiteralPath 'loop-empty-2.txt' -Value '2'" });
            model.EnqueueTool("run_terminal", new { command = "Set-Content -LiteralPath 'loop-empty-3.txt' -Value '3'" });
            model.EnqueueText("silent commands completed");
            var result = await workspace.ApproveSessionAsync(approval.Id, cancellationToken: ct);
            Check(result.Approvals.Count == 0 && File.Exists(Path.Combine(root, "loop-empty-3.txt")),
                "distinct successful commands with empty output are not mistaken for a loop");
        }
        Console.WriteLine("Terminal loop prevention checks passed.");
    }

    static async Task CheckTerminalResultAsync(FakeModel model, ConcurrentQueue<string> output, string root, string keyName, CancellationToken ct)
    {
        var profile = new AgentProfile { Name = "Terminal result", Endpoint = model.Endpoint, Model = "fake-model",
            KeyEnvironmentVariable = keyName, WorkspaceRoot = root, Terminal = true, Files = true };
        using var workspace = new HarnessWorkspace(new HarnessSettings(profile.Endpoint, profile.Model,
            profile.KeyEnvironmentVariable, root, profile), output.Enqueue);
        await workspace.InitializeAsync(ct);
        model.EnqueueTool("run_terminal", new { command = "Write-Output 'generic-result-42'; [Environment]::OSVersion.Version.ToString()" });
        var approval = (await workspace.SendAsync("check computer version", cancellationToken: ct)).Approvals.Single();
        Check(approval.Details.Contains("发送给当前模型") && approval.Details.Contains("敏感信息") &&
            !output.Any(s => s.Contains("generic-result-42")), "terminal execution and output disclosure require approval");
        model.EnqueueText("version summarized");
        await workspace.DecideAsync(approval.Id, true, cancellationToken: ct);
        using (var request = JsonDocument.Parse(model.Requests.Last()))
        {
            var result = request.RootElement.GetProperty("messages").EnumerateArray().Last(m => m.GetProperty("role").GetString() == "tool").GetRawText();
            Check(result.Contains("generic-result-42") && result.Contains(Environment.OSVersion.Version.ToString()) &&
                result.Contains("Exit code: 0") && output.Any(s => s.Contains("generic-result-42")),
                "approved arbitrary terminal output and exit code reach both model and local log");
        }

        model.EnqueueTool("run_terminal", new { command = $"Write-Output $env:{keyName}; [Console]::Error.WriteLine('failure-detail-42'); exit 7" });
        approval = (await workspace.SendAsync("run failing command", cancellationToken: ct)).Approvals.Single();
        model.EnqueueText("failure summarized");
        await workspace.DecideAsync(approval.Id, true, cancellationToken: ct);
        using (var request = JsonDocument.Parse(model.Requests.Last()))
        {
            var result = request.RootElement.GetProperty("messages").EnumerateArray().Last(m => m.GetProperty("role").GetString() == "tool").GetRawText();
            Check(result.Contains("Exit code: 7") && result.Contains("failure-detail-42") && !result.Contains("local-test-key"),
                "failure exit code and stderr reach model while configured API key is redacted");
        }

        model.EnqueueTool("run_terminal", new { command = "Write-Output 'bounded-prefix'; Write-Output ('x' * 10000)" });
        approval = (await workspace.SendAsync("large output", cancellationToken: ct)).Approvals.Single();
        model.EnqueueText("large output summarized");
        await workspace.DecideAsync(approval.Id, true, cancellationToken: ct);
        using (var request = JsonDocument.Parse(model.Requests.Last()))
        {
            var result = request.RootElement.GetProperty("messages").EnumerateArray().Last(m => m.GetProperty("role").GetString() == "tool").GetRawText();
            Check(result.Contains("bounded-prefix") && result.Contains("Output truncated at 8192 characters") && result.Length < 8500,
                "large output is bounded and explicitly marked as truncated");
        }

        var marker = Path.Combine(root, "terminal-denied.txt");
        model.EnqueueTool("run_terminal", new { command = "Set-Content -LiteralPath 'terminal-denied.txt' -Value 'not allowed'" });
        approval = (await workspace.SendAsync("deny command", cancellationToken: ct)).Approvals.Single();
        model.EnqueueText("command denied");
        await workspace.DecideAsync(approval.Id, false, cancellationToken: ct);
        Check(!File.Exists(marker), "denied terminal command does not execute");

        model.EnqueueTool("write_workspace_file", new { path = "terminal-session-approval.txt", content = "approved" });
        approval = (await workspace.SendAsync("enable session approval", cancellationToken: ct)).Approvals.Single();
        Check(approval.Details.Contains("后续终端命令") && approval.Details.Contains("输出发送给模型"),
            "non-terminal approval discloses terminal output sharing before session-wide approval");
        model.EnqueueText("session approved");
        await workspace.ApproveSessionAsync(approval.Id, cancellationToken: ct);
        model.EnqueueTool("run_terminal", new { command = "Write-Output 'session-terminal-result-42'" });
        model.EnqueueText("session terminal result summarized");
        var automatic = await workspace.SendAsync("run another command", cancellationToken: ct);
        using (var request = JsonDocument.Parse(model.Requests.Last()))
        {
            var result = request.RootElement.GetProperty("messages").EnumerateArray().Last(m => m.GetProperty("role").GetString() == "tool").GetRawText();
            Check(automatic.Approvals.Count == 0 && result.Contains("session-terminal-result-42"),
                "session-approved terminal output reaches the model without another approval");
        }
        Console.WriteLine("Generic terminal result checks passed.");
    }

    static async Task CheckAutomaticAsync(FakeModel model, ConcurrentQueue<string> output, string root, string keyName, CancellationToken ct)
    {
        var mem = Path.Combine(root, "auto-memory");
        var skills = Path.Combine(root, "auto-skills");
        Directory.CreateDirectory(mem);
        Directory.CreateDirectory(Path.Combine(skills, "example", "references"));
        await File.WriteAllTextAsync(Path.Combine(mem, "facts.txt"), "persistent-memory-v1 local-test-key sk-1234567890abcdef\n{\"api_key\":\"quoted-secret-12345\"}\nAuthorization: Bearer bearer-secret-12345", ct);
        var definition = Path.Combine(skills, "example", "SKILL.md");
        await File.WriteAllTextAsync(definition, "---\nname: example\ndescription: skill-advertisement-v1\n---\nprivate-skill-body-v1", ct);
        await File.WriteAllTextAsync(Path.Combine(skills, "example", "references", "guide.md"), "private-resource-content local-test-key", ct);
        await File.WriteAllTextAsync(Path.Combine(root, "outside.txt"), "outside-resource-secret", ct);
        var profile = new AgentProfile { Name = "Automatic", Endpoint = model.Endpoint, Model = "fake-model", KeyEnvironmentVariable = keyName,
            WorkspaceRoot = root, MemoryDirectory = "auto-memory", SkillsDirectory = "auto-skills" };
        HarnessSettings Settings(AgentProfile p) => new(p.Endpoint, p.Model, p.KeyEnvironmentVariable, p.ScriptsDirectory, p);
        using (var disabled = new HarnessWorkspace(Settings(profile), output.Enqueue))
        {
            await disabled.InitializeAsync(ct);
            model.EnqueueText("disabled");
            await disabled.SendAsync("hello", cancellationToken: ct);
            Check(!model.Requests.Last().Contains("persistent-memory") && !model.Requests.Last().Contains("skill-advertisement") &&
                !model.Requests.Last().Contains("load_skill") && !model.Requests.Last().Contains("search_web"), "automatic capabilities disabled by default");
        }
        using (var disabled = new HarnessWorkspace(Settings(profile with { MemoryDirectory = "missing-auto-memory", SkillsDirectory = "missing-auto-skills" }), output.Enqueue))
        {
            await disabled.InitializeAsync(ct);
            model.EnqueueText("disabled directories not touched");
            await disabled.SendAsync("hello", cancellationToken: ct);
            Check(!Directory.Exists(Path.Combine(root, "missing-auto-memory")), "disabled automatic memory never reads/creates configured missing directory");
            Check(!Directory.Exists(Path.Combine(root, "missing-auto-skills")), "disabled automatic skills never reads/creates configured missing directory");
        }
        foreach (var item in new[]
        {
            (Profile: profile with { AutoSkills = true, SkillsDirectory = "missing-auto-skills/nested" }, Directory: "missing-auto-skills/nested"),
            (Profile: profile with { AutoMemory = true, MemoryDirectory = "missing-auto-memory/nested" }, Directory: "missing-auto-memory/nested"),
            (Profile: profile with { Skills = true, SkillsDirectory = "manual-skills/nested" }, Directory: "manual-skills/nested"),
            (Profile: profile with { FileMemory = true, MemoryDirectory = "manual-memory/nested" }, Directory: "manual-memory/nested")
        })
        {
            using var created = new HarnessWorkspace(Settings(item.Profile), output.Enqueue);
            await created.InitializeAsync(ct);
            Check(Directory.Exists(Path.Combine(root, item.Directory)), "enabled context directory is created recursively");
            model.EnqueueText("empty context ready");
            await created.SendAsync("hello", cancellationToken: ct);
        }
        var newRoot = Path.Combine(root, "new-workspace", "nested");
        using (var created = new HarnessWorkspace(Settings(profile with { WorkspaceRoot = newRoot, AutoMemory = true, AutoSkills = true }), output.Enqueue))
        {
            await created.InitializeAsync(ct);
            Check(Directory.Exists(Path.Combine(newRoot, "auto-memory")) && Directory.Exists(Path.Combine(newRoot, "auto-skills")), "new workspace and enabled context directories are created");
        }
        try
        {
            using var escaped = new HarnessWorkspace(Settings(profile with { AutoMemory = true, MemoryDirectory = "../outside-memory" }), output.Enqueue);
            throw new Exception("FAIL: escaped context directory accepted");
        }
        catch (UnauthorizedAccessException) { }
        var collision = Path.Combine(root, "context-file");
        await File.WriteAllTextAsync(collision, "not a directory", ct);
        try
        {
            using var invalid = new HarnessWorkspace(Settings(profile with { AutoMemory = true, MemoryDirectory = "context-file" }), output.Enqueue);
            throw new Exception("FAIL: file accepted as context directory");
        }
        catch (IOException) { }
        // Default new fields are omitted, preserving the exact historical SHA256 serialization binding.
        var legacyNode = System.Text.Json.Nodes.JsonNode.Parse(JsonSerializer.Serialize(profile))!.AsObject();
        foreach (var name in new[] { "AutoMemory", "AutoSkills", "WebSearch", "SearchEndpoint" }) legacyNode.Remove(name);
        var legacyHash = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(Encoding.UTF8.GetBytes(legacyNode.ToJsonString(new JsonSerializerOptions { WriteIndented = false }))));
        var legacy = new StoredConversation { ProfileId = profile.Id, Binding = legacyHash, ProfileSnapshot = profile, Session = JsonSerializer.SerializeToElement(new { }) };
        PlatformStore.ValidateBinding(legacy, profile);
        Check(legacyHash == profile.Binding, "legacy default profile binding byte-identical");
        foreach (var changed in new[] { profile with { AutoMemory = true }, profile with { AutoSkills = true }, profile with { WebSearch = true },
            profile with { SearchEndpoint = "https://example.invalid/search" } })
        {
            try { PlatformStore.ValidateBinding(legacy, changed); throw new Exception("FAIL: new capability accepted old binding"); }
            catch (InvalidOperationException) { }
        }
        profile = profile with { AutoMemory = true, AutoSkills = true };
        StoredConversation stored;
        using (var automatic = new HarnessWorkspace(Settings(profile), output.Enqueue))
        {
            await automatic.InitializeAsync(ct);
            model.EnqueueText("automatic");
            await automatic.SendAsync("hello automatic", cancellationToken: ct);
            var request = model.Requests.Last();
            Check(request.Contains("persistent-memory-v1") && request.Contains("skill-advertisement-v1") &&
                !request.Contains("private-skill-body-v1") && !request.Contains("sk-1234567890abcdef") &&
                !request.Contains("quoted-secret-12345") && !request.Contains("bearer-secret-12345"), "real memory injected and native skills advertise metadata only with credential redaction");
            using (var parsed = JsonDocument.Parse(request))
                Check(!parsed.RootElement.GetProperty("messages").GetRawText().Contains("local-test-key"), "automatic memory never sends model key as data");
            Dictionary<string, object> SkillArgs(string name, string? resource = null)
            {
                using var doc = JsonDocument.Parse(model.Requests.Last());
                var props = doc.RootElement.GetProperty("tools").EnumerateArray().Single(t =>
                    t.GetProperty("function").GetProperty("name").GetString() == name).GetProperty("function").GetProperty("parameters").GetProperty("properties");
                return props.EnumerateObject().ToDictionary(p => p.Name, p => (object)(p.Name.Contains("resource", StringComparison.OrdinalIgnoreCase) ? resource! : "example"));
            }
            var loadArgs = SkillArgs("load_skill");
            model.EnqueueTool("load_skill", loadArgs);
            var approval = (await automatic.SendAsync("load example", cancellationToken: ct)).Approvals.Single();
            Check(approval.Task == "load_skill" && approval.Details.Contains("example"), "native skill approval displays SDK arguments");
            model.EnqueueText("skill refused");
            await automatic.DecideAsync(approval.Id, false, cancellationToken: ct);
            Check(!model.Requests.Last().Contains("private-skill-body-v1"), "skill rejected without body disclosure");
            model.EnqueueTool("load_skill", loadArgs);
            approval = (await automatic.SendAsync("load approved", cancellationToken: ct)).Approvals.Single();
            model.EnqueueText("skill loaded");
            await automatic.DecideAsync(approval.Id, true, cancellationToken: ct);
            Check(model.Requests.Last().Contains("private-skill-body-v1"), "real SDK load_skill approved via one-shot grant");
            using (var schema = JsonDocument.Parse(model.Requests.Last()))
                Check(!schema.RootElement.GetProperty("tools").EnumerateArray().Any(t =>
                    t.GetProperty("function").GetProperty("name").GetString() == "run_skill_script"), "skill execution not advertised; no runner or arbitrary shell enabled");
            var resourceArgs = SkillArgs("read_skill_resource", "references/guide.md");
            model.EnqueueTool("read_skill_resource", resourceArgs);
            approval = (await automatic.SendAsync("read resource", cancellationToken: ct)).Approvals.Single();
            Check(!model.Requests.Last().Contains("private-resource-content"), "skill resource waits for approval");
            model.EnqueueText("resource read");
            await automatic.DecideAsync(approval.Id, true, cancellationToken: ct);
            Check(model.Requests.Last().Contains("private-resource-content"), "real SDK resource approved");
            using (var parsed = JsonDocument.Parse(model.Requests.Last()))
                Check(!parsed.RootElement.GetProperty("messages").GetRawText().Contains("local-test-key"), "native resource credentials redacted before model transmission");
            await File.WriteAllTextAsync(Path.Combine(mem, "facts.txt"), "persistent-memory-v2", ct);
            await File.WriteAllTextAsync(definition, "---\nname: example\ndescription: skill-advertisement-v2\n---\nprivate-skill-body-v2", ct);
            model.EnqueueText("refreshed");
            await automatic.SendAsync("refresh files", cancellationToken: ct);
            Check(model.Requests.Last().Contains("persistent-memory-v2") && model.Requests.Last().Contains("skill-advertisement-v2"), "memory and skill metadata refresh next turn");
            Check(!model.Requests.Last().Contains("persistent-memory-v1"), "automatic memory context does not accumulate obsolete directory snapshots in conversation");
            model.EnqueueTool("load_skill", loadArgs);
            approval = (await automatic.SendAsync("changed skill", cancellationToken: ct)).Approvals.Single();
            await File.AppendAllTextAsync(definition, "\nchanged-after-approval", ct);
            model.EnqueueText("changed skill refused");
            await automatic.DecideAsync(approval.Id, true, cancellationToken: ct);
            Check(!model.Requests.Last().Contains("changed-after-approval"), "native skill hash grant rejects changed body");
            model.EnqueueTool("read_skill_resource", SkillArgs("read_skill_resource", "../../outside.txt"));
            approval = (await automatic.SendAsync("escape resource", cancellationToken: ct)).Approvals.Single();
            model.EnqueueText("escape blocked");
            await automatic.DecideAsync(approval.Id, true, cancellationToken: ct);
            Check(!model.Requests.Last().Contains("outside-resource-secret"), "native resource traversal cannot escape");
            model.EnqueueTool("load_skill", loadArgs);
            await automatic.SendAsync("leave unresolved", cancellationToken: ct);
            stored = new StoredConversation { ProfileId = profile.Id, Binding = profile.Binding, ProfileSnapshot = profile, UnsafeToResume = true,
                Session = await automatic.SerializeAsync(ct) };
        }
        using (var resumed = new HarnessWorkspace(Settings(profile), output.Enqueue))
        {
            await resumed.RestoreAsync(stored, profile, ct);
            Check(resumed.PendingApprovals.Count == 0, "native skill approval never restored as grant");
            await File.WriteAllTextAsync(Path.Combine(mem, "facts.txt"), "cross-session-memory", ct);
            model.EnqueueText("cross session");
            await resumed.SendAsync("continue", cancellationToken: ct);
            Check(model.Requests.Last().Contains("cross-session-memory") && model.Requests.Last().Contains("reject", StringComparison.OrdinalIgnoreCase),
                "cross-session memory reloaded and native stale approval rejected");
        }
        using (var fresh = new HarnessWorkspace(Settings(profile), output.Enqueue))
        {
            await fresh.InitializeAsync(ct);
            model.EnqueueText("independent new session");
            await fresh.SendAsync("hello", cancellationToken: ct);
            Check(model.Requests.Last().Contains("cross-session-memory") && !model.Requests.Last().Contains("hello automatic"),
                "independent new session loads persistent user memory without copying chat");
        }
        // Validate corrupt/over-budget directories before any fake model request.
        foreach (var bad in new[] { new string('x', 65537), "\0invalid" })
        {
            await File.WriteAllTextAsync(Path.Combine(mem, "facts.txt"), bad, ct);
            using var invalid = new HarnessWorkspace(Settings(profile with { AutoSkills = false }), output.Enqueue);
            await invalid.InitializeAsync(ct);
            var before = model.Requests.Count;
            try { await invalid.SendAsync("invalid context", cancellationToken: ct); throw new Exception("FAIL: invalid memory accepted"); }
            catch (InvalidDataException) { }
            Check(model.Requests.Count == before, "memory corrupt/over-budget fails explicitly before model");
        }
        await File.WriteAllTextAsync(Path.Combine(mem, "facts.txt"), "safe", ct);
        await File.WriteAllTextAsync(definition, "invalid frontmatter", ct);
        using (var invalid = new HarnessWorkspace(Settings(profile with { AutoMemory = false }), output.Enqueue))
        {
            await invalid.InitializeAsync(ct);
            try { await invalid.SendAsync("bad skill", cancellationToken: ct); throw new Exception("FAIL: corrupt skill accepted"); }
            catch (InvalidDataException) { }
        }
        await File.WriteAllTextAsync(definition, "---\nname: example\ndescription: valid\n---\nbody", ct);
        async Task RefuseDirectory(AgentProfile p, string label)
        {
            using var invalid = new HarnessWorkspace(Settings(p), output.Enqueue);
            await invalid.InitializeAsync(ct);
            var before = model.Requests.Count;
            try { await invalid.SendAsync("invalid directory", cancellationToken: ct); throw new Exception("FAIL: " + label); }
            catch (Exception ex) when (ex is InvalidDataException or UnauthorizedAccessException or DecoderFallbackException or JsonException) { }
            Check(model.Requests.Count == before, label + " fails before metadata/model transmission");
        }
        await File.WriteAllTextAsync(definition, "---\nname: example\ndescription: local-test-key\n---\nbody", ct);
        await RefuseDirectory(profile with { AutoMemory = false }, "credential-bearing skill metadata");
        await File.WriteAllTextAsync(definition, new string('x', 65537), ct);
        await RefuseDirectory(profile with { AutoMemory = false }, "oversize SKILL.md");
        await File.WriteAllTextAsync(definition, "---\nname: example\ndescription: valid\n---\nbody", ct);
        await File.WriteAllTextAsync(Path.Combine(mem, "bad.json"), "{bad-json", ct);
        await RefuseDirectory(profile with { AutoSkills = false }, "malformed JSON memory");
        File.Delete(Path.Combine(mem, "bad.json"));
        var excessive = Path.Combine(root, "excess-context");
        Directory.CreateDirectory(excessive);
        for (int i = 0; i < 129; i++) await File.WriteAllTextAsync(Path.Combine(excessive, i + ".txt"), "x", ct);
        await RefuseDirectory(profile with { AutoSkills = false, MemoryDirectory = "excess-context" }, "memory file-count budget");
        await RefuseDirectory(profile with { AutoMemory = false, SkillsDirectory = "excess-context" }, "skills file-count metadata budget");
        Directory.Delete(excessive, true);
        Directory.CreateDirectory(excessive);
        for (int i = 0; i < 5; i++) await File.WriteAllTextAsync(Path.Combine(excessive, i + ".txt"), new string('a', 60000), ct);
        await RefuseDirectory(profile with { AutoSkills = false, MemoryDirectory = "excess-context" }, "memory total-byte budget");
        Directory.Delete(excessive, true);
        Directory.CreateDirectory(excessive);
        await File.WriteAllBytesAsync(Path.Combine(excessive, "bad.txt"), [0xFF, 0xFF], ct);
        await RefuseDirectory(profile with { AutoSkills = false, MemoryDirectory = "excess-context" }, "invalid UTF8 memory");
        Directory.Delete(excessive, true);
        var junction = Path.Combine(skills, "escape");
        try
        {
            if (OperatingSystem.IsWindows())
            {
                using var process = System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("cmd.exe")
                {
                    Arguments = $"/c mklink /J \"{junction}\" \"{mem}\"", UseShellExecute = false, CreateNoWindow = true,
                    RedirectStandardOutput = true, RedirectStandardError = true
                })!;
                await process.WaitForExitAsync(ct);
                Check(process.ExitCode == 0, "automatic context test junction created");
            }
            else Directory.CreateSymbolicLink(junction, mem);
            await RefuseDirectory(profile with { AutoMemory = false }, "skills junction escape rejected before native scanning");
            await RefuseDirectory(profile with { AutoSkills = false, MemoryDirectory = "auto-skills" }, "memory junction escape rejected before scanning");
        }
        finally { if (Directory.Exists(junction)) Directory.Delete(junction); }
        var store = new PlatformStore(Path.Combine(root, "automatic-cache"));
        await using var search = new MockSearch();
        profile = profile with { WebSearch = true, SearchEndpoint = search.Endpoint };
        store.SaveProfiles([profile]);
        Check(store.LoadProfiles().Single().Binding == profile.Binding && store.LoadProfiles().Single().AutoSkills &&
            store.LoadProfiles().Single().AutoMemory && store.LoadProfiles().Single().SearchEndpoint == search.Endpoint, "profile automatic flags and search endpoint persist");
        var ui = new AgentWorkspaceViewModel(store);
        Check(ui.EnableAutoMemory && ui.EnableAutoSkills && ui.EnableWebSearch && ui.SearchEndpoint == search.Endpoint, "UI loads automatic capability bindings");
        ui.SaveProfileCommand.Execute(null);
        Check(store.LoadProfiles().Single().Binding == profile.Binding, "UI capture preserves all new config/binding");
        var snapshot = new StoredConversation { ProfileId = profile.Id, Binding = profile.Binding, ProfileSnapshot = profile, Session = JsonSerializer.SerializeToElement(new { }) };
        store.Save(snapshot);
        ui.EnableAutoMemory = false; ui.EnableAutoSkills = false; ui.EnableWebSearch = false; ui.SearchEndpoint = "";
        ui.SaveProfileCommand.Execute(null);
        Check(!ui.EnableAutoMemory && !ui.EnableAutoSkills && !ui.EnableWebSearch && ui.SearchEndpoint == "" &&
            store.Load(snapshot.Id).ProfileSnapshot?.Binding == profile.Binding,
            "history retains its profile snapshot without restoring it into the active configuration");
        var legacyStore = new PlatformStore(Path.Combine(root, "legacy-automatic-cache"));
        File.WriteAllText(Path.Combine(legacyStore.Root, "profiles.json"), JsonSerializer.Serialize(new { Version = 1, Profiles = new[] { legacy.ProfileSnapshot }, SelectedProfileId = legacy.ProfileId }));
        legacyStore.Save(legacy);
        Check(!legacyStore.LoadProfiles().Single().AutoMemory && !legacyStore.LoadProfiles().Single().AutoSkills &&
            legacyStore.Load(legacy.Id).ProfileSnapshot!.Binding == legacyHash, "actual v1 profiles and bound snapshot cache remain restorable");
        PlatformStore.ValidateBinding(legacyStore.Load(legacy.Id), legacyStore.LoadProfiles().Single());
        legacyStore.SaveProfiles(legacyStore.LoadProfiles());
        using (var version = JsonDocument.Parse(File.ReadAllText(Path.Combine(legacyStore.Root, "profiles.json"))))
            Check(version.RootElement.GetProperty("Version").GetInt32() == 2, "profile cache migrated explicitly to v2");
        StoredConversation searchPending;
        var searchProfile = profile with { AutoMemory = false, AutoSkills = false };
        using (var online = new HarnessWorkspace(Settings(profile with { AutoMemory = false, AutoSkills = false }), output.Enqueue))
        {
            await online.InitializeAsync(ct);
            async Task<HarnessApproval> Ask(string query)
            {
                model.EnqueueTool("search_web", new { query });
                return (await online.SendAsync("search", cancellationToken: ct)).Approvals.Single();
            }
            var approval = await Ask("汉字 & a+b?");
            Check(search.Requests.Count == 0 && approval.Details.Contains("汉字"), "search no network before approval and exact query disclosure");
            model.EnqueueText("declined search");
            await online.DecideAsync(approval.Id, false, cancellationToken: ct);
            Check(search.Requests.Count == 0, "rejected search causes zero requests");
            approval = await Ask("汉字 & a+b?");
            model.EnqueueText("search complete");
            await online.DecideAsync(approval.Id, true, cancellationToken: ct);
            Check(search.Requests.Count == 1 && search.Requests.Single().Contains("format=json") &&
                search.Requests.Single().Contains(Uri.EscapeDataString("汉字 & a+b?")), "approved SearXNG query encoded and JSON format specified");
            Check(!search.Requests.Single().Contains("local-test-key") && !search.Requests.Single().Contains("Authorization"), "search client sends no model credential");
            Check(model.Requests.Last().Contains("mock-title") && model.Requests.Last().Contains("mock-snippet") &&
                model.Requests.Last().Contains("citation-only") && model.Requests.Last().Contains("mock-engine") &&
                search.Requests.Count == 1, "search returns title URL snippet source without accessing result URL");
            var invoke = typeof(HarnessWorkspace).GetMethod("SearchWebAsync", System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance)!;
            var blocked = await (Task<string>)invoke.Invoke(online, ["different query", ct])!;
            Check(blocked.Contains("blocked") && search.Requests.Count == 1, "direct/altered search arguments cannot bypass unused matching grant");
            foreach (var mode in new[] { "failure", "oversize", "chunked-oversize", "redirect", "badjson" })
            {
                search.Mode = mode;
                approval = await Ask(mode);
                var before = search.Requests.Count;
                model.EnqueueText("explicit search failure");
                await online.DecideAsync(approval.Id, true, cancellationToken: ct);
                Check(search.Requests.Count == before + 1 && model.Requests.Last().Contains("Search failed explicitly"),
                    "search " + mode + " fails explicitly with no redirect/result fetch");
            }
            approval = await Ask("unresolved search");
            searchPending = new StoredConversation { ProfileId = searchProfile.Id, Binding = searchProfile.Binding, ProfileSnapshot = searchProfile,
                Session = await online.SerializeAsync(ct), UnsafeToResume = true };
            model.EnqueueText("unresolved declined");
            await online.DecideAsync(approval.Id, false, cancellationToken: ct);
            search.Mode = "delay";
            approval = await Ask("cancel");
            using var cancel = CancellationTokenSource.CreateLinkedTokenSource(ct);
            cancel.CancelAfter(TimeSpan.FromMilliseconds(250));
            await ExpectCancellationAsync(online.DecideAsync(approval.Id, true, cancellationToken: cancel.Token), "cancel while waiting for gate");
        }
        using (var restored = new HarnessWorkspace(Settings(searchProfile), output.Enqueue))
        {
            await restored.RestoreAsync(searchPending, searchProfile, ct);
            var before = search.Requests.Count;
            model.EnqueueText("search approval invalidated");
            await restored.SendAsync("resume safely", cancellationToken: ct);
            Check(search.Requests.Count == before && restored.PendingApprovals.Count == 0, "restored search approvals cannot replay network disclosure");
        }
        foreach (var query in new[] { "local-test-key", "api_key=sk-1234567890abcdef", "{\"api_key\":\"quoted-secret-12345\"}", "Bearer bearer-secret-12345", new string('q', 513) })
        {
            using var invalid = new HarnessWorkspace(Settings(profile with { AutoMemory = false, AutoSkills = false }), output.Enqueue);
            await invalid.InitializeAsync(ct);
            model.EnqueueTool("search_web", new { query });
            var before = search.Requests.Count;
            try { await invalid.SendAsync("unsafe search", cancellationToken: ct); throw new Exception("FAIL: unsafe search approval accepted"); }
            catch (ArgumentException) { }
            Check(search.Requests.Count == before, "secret/oversize query refused without search request");
        }
        Console.WriteLine("PASS: automatic memory refresh/persistence/budgets, native skill discovery/approval/resources, SearXNG mock HTTP consent/encoding/failures/cancel and legacy profile binding");
    }

    static void CheckHistoryIsolation(string root)
    {
        var store = new PlatformStore(Path.Combine(root, "history-isolation-cache"));
        var profile = new AgentProfile { Name = "Healthy Agent", WorkspaceRoot = root };
        var second = profile with { Id = Guid.NewGuid(), Name = "Empty Agent" };
        store.SaveProfiles([profile, second], profile.Id);
        var healthy = new StoredConversation { ProfileId = profile.Id, Binding = profile.Binding,
            ProfileSnapshot = profile, Name = "Healthy history", Transcript = "searchable",
            Session = JsonSerializer.SerializeToElement(new { }) };
        store.Save(healthy);
        var brokenId = Guid.NewGuid();
        var brokenPath = Path.Combine(store.Root, brokenId.ToString("N") + ".session.json");
        foreach (var content in new[]
        {
            "{broken-json",
            JsonSerializer.Serialize(healthy with { Id = brokenId, Version = 99 }),
            JsonSerializer.Serialize(healthy with { Id = brokenId, HarnessVersion = "incompatible" }),
            JsonSerializer.Serialize(healthy with { Id = brokenId, Name = null! })
        })
        {
            File.WriteAllText(brokenPath, content);
            Check(store.Search("SEARCHABLE", profile.Id).Single().Id == healthy.Id,
                "one corrupt/incompatible history does not hide healthy record");
            Check(store.SearchIssues.Count == 1 && store.SearchIssues[0].FileName == Path.GetFileName(brokenPath) &&
                !string.IsNullOrWhiteSpace(store.SearchIssues[0].Message), "per-file history diagnostic visible");
            var ui = new AgentWorkspaceViewModel(store);
            Check(ui.Sessions.Single().Id == healthy.Id && ui.HistoryWarning.Contains(Path.GetFileName(brokenPath)) &&
                ui.Status.Contains("警告"), "startup displays history warning without losing healthy sessions");
            ui.SelectedProfile = ui.Profiles.Single(p => p.Id == second.Id);
            ui.DeleteProfileCommand.Execute(null);
            Check(ui.Profiles.Count == 2 && store.LoadProfiles().Count == 2 &&
                ui.Status.Contains("无法确认归属") && ui.Status.Contains(Path.GetFileName(brokenPath)),
                "unattributable history blocks agent deletion regardless of the selected profile");
        }
        File.Delete(brokenPath);
        var invalidName = Path.Combine(store.Root, "invalid.session.json");
        File.WriteAllText(invalidName, "{}");
        Check(store.Search("").Count == 1 && store.SearchIssues.Single().FileName == Path.GetFileName(invalidName),
            "invalid session filename isolated with diagnostic");
        File.Delete(invalidName);
        var recovered = new AgentWorkspaceViewModel(store);
        Check(recovered.HistoryWarning == "" && store.SearchIssues.Count == 0, "repaired histories clear warnings");
        recovered.SelectedProfile = recovered.Profiles.Single(p => p.Id == second.Id);
        recovered.DeleteProfileCommand.Execute(null);
        Check(store.LoadProfiles().Single().Id == profile.Id, "healthy empty agent remains deletable");

        var oldProfile = profile with { Model = "old-model" };
        var oldSession = healthy with { Id = Guid.NewGuid(), Binding = oldProfile.Binding, ProfileSnapshot = oldProfile };
        store.Save(oldSession);
        var storedOldSession = store.Load(oldSession.Id);
        try
        {
            PlatformStore.ValidateBinding(storedOldSession, profile);
            throw new InvalidOperationException("FAIL: changed profile must not resume a bound session");
        }
        catch (InvalidOperationException ex) when (ex.Message.Contains("绑定的 Agent 配置不同")) { }
        Check(storedOldSession.ProfileSnapshot?.Binding == oldProfile.Binding,
            "historical profile snapshots remain metadata while changed bindings stay blocked");

        var profilesPath = Path.Combine(store.Root, "profiles.json");
        File.Delete(profilesPath);
        Directory.CreateDirectory(profilesPath);
        recovered.NewProfileCommand.Execute(null);
        Check(recovered.Profiles.Count == 1 && recovered.SelectedProfile?.Id == profile.Id &&
            recovered.Status.Contains("新增配置失败"), "failed new-profile save never adds ghost profile");
        Directory.Delete(profilesPath);
        File.WriteAllText(profilesPath, "{broken-profiles");
        var unavailable = new AgentWorkspaceViewModel(store);
        Check(!unavailable.CanEditSettings && !unavailable.CanConnect && unavailable.Status.Contains("加载失败"),
            "failed cache initialization disables persistent operations");
        foreach (var command in new CommunityToolkit.Mvvm.Input.IRelayCommand[]
        {
            unavailable.SaveProfileCommand, unavailable.NewProfileCommand, unavailable.DeleteProfileCommand,
            unavailable.DeleteSessionCommand, unavailable.RenameSessionCommand,
            unavailable.RefreshSessionsCommand
        })
        {
            unavailable.Status = "";
            command.Execute(null);
            Check(unavailable.Status.Contains("缓存不可用") && unavailable.Profiles.Count == 0,
                "unavailable cache commands expose consistent error without ghost profiles");
        }
        Check(File.ReadAllText(profilesPath) == "{broken-profiles", "failed initialization never overwrites damaged cache");
    }

    static async Task CheckCompactionPersistenceAsync(FakeModel model, ConcurrentQueue<string> output, string root, string keyName, CancellationToken ct)
    {
        CheckRequestSourceAttributionSerialization();
        var profile = new AgentProfile { Name = "Compaction checks", Endpoint = model.Endpoint, Model = "fake-model",
            KeyEnvironmentVariable = keyName, WorkspaceRoot = root, ScriptsDirectory = root,
            Compaction = true, ContextTokens = 8192, OutputTokens = 1024 };
        var settings = new HarnessSettings(profile.Endpoint, profile.Model, profile.KeyEnvironmentVariable, profile.ScriptsDirectory, profile);
        using var workspace = new HarnessWorkspace(settings, output.Enqueue);
        await workspace.InitializeAsync(ct);
        model.EnqueueText("first compaction answer");
        await workspace.SendAsync("first compaction question", cancellationToken: ct);
        var session = new StoredConversation { ProfileId = profile.Id, Binding = profile.Binding,
            ProfileSnapshot = profile, Session = await workspace.SerializeAsync(ct) };

        using var restored = new HarnessWorkspace(settings, output.Enqueue);
        await restored.RestoreAsync(session, profile, ct);
        model.EnqueueText("restored compaction answer");
        var result = await restored.SendAsync("continue after compaction restore", cancellationToken: ct);
        var state = await restored.SerializeAsync(ct);
        Check(result.Text.Contains("restored compaction answer") &&
            state.GetProperty("stateBag").GetProperty("AgentModeProvider").GetProperty("currentMode").GetString() == "execute",
            "compaction session serializes, restores, and continues in execute mode");
        Console.WriteLine("Compaction session persistence checks passed.");
    }

    static void CheckRequestSourceAttributionSerialization()
    {
        var factory = typeof(HarnessWorkspace).GetMethod("CreateSessionSerializerOptions", BindingFlags.NonPublic | BindingFlags.Static)
            ?? throw new InvalidOperationException("Session serializer options factory not found.");
        var options = factory.Invoke(null, null) as JsonSerializerOptions
            ?? throw new InvalidOperationException("Session serializer options were not created.");
        var message = new ChatMessage(ChatRole.Assistant, "answer")
        {
            AdditionalProperties = new AdditionalPropertiesDictionary
            {
                ["source"] = new AgentRequestMessageSourceAttribution(AgentRequestMessageSourceType.ChatHistory, "history")
            }
        };

        var json = JsonSerializer.SerializeToElement(message, options);
        var attribution = json.GetProperty("additionalProperties").GetProperty("source");
        Check(attribution.GetProperty("sourceId").GetString() == "history" &&
            attribution.TryGetProperty("sourceType", out var sourceType) && sourceType.ValueKind != JsonValueKind.Null,
            "request source attribution in message additional properties serializes");
        var restored = JsonSerializer.Deserialize<ChatMessage>(json, options);
        Check(restored?.AdditionalProperties?.ContainsKey("source") == true,
            "request source attribution message additional properties deserializes");
    }

    static async Task CheckSessionSerializationWithoutReflectionAsync(FakeModel model, string root, string keyName, CancellationToken ct)
    {
        using var workspace = new HarnessWorkspace(new HarnessSettings(model.Endpoint, "fake-model", keyName, root), _ => { });
        await workspace.InitializeAsync(ct);
        var session = typeof(HarnessWorkspace).GetField("_session", BindingFlags.NonPublic | BindingFlags.Instance)?.GetValue(workspace) as AgentSession
            ?? throw new InvalidOperationException("Harness session was not initialized.");
        var agent = typeof(HarnessWorkspace).GetField("_agent", BindingFlags.NonPublic | BindingFlags.Instance)?.GetValue(workspace) as AIAgent
            ?? throw new InvalidOperationException("Harness agent was not initialized.");
        var history = agent.GetService<InMemoryChatHistoryProvider>()
            ?? throw new InvalidOperationException("In-memory chat history provider was not registered.");
        history.GetMessages(session).Add(new ChatMessage(ChatRole.Assistant, "attributed response")
        {
            AdditionalProperties = new AdditionalPropertiesDictionary
            {
                [AgentRequestMessageSourceAttribution.AdditionalPropertiesKey] = new AgentRequestMessageSourceAttribution(AgentRequestMessageSourceType.ChatHistory, "history")
            }
        });
        var state = await workspace.SerializeAsync(ct);
        Check(state.GetProperty("stateBag").GetProperty("AgentModeProvider")
            .GetProperty("currentMode").GetString() == "execute", "session serialization works with reflection disabled");
        Check(state.GetProperty("stateBag").GetProperty("InMemoryChatHistoryProvider").GetProperty("messages")[0]
            .GetProperty("additionalProperties").GetProperty(AgentRequestMessageSourceAttribution.AdditionalPropertiesKey).GetProperty("sourceId").GetString() == "history",
            "session serializes attributed chat messages with production options");
    }

    static async Task CheckPlatformAsync(FakeModel model, ConcurrentQueue<string> output, string root, string keyName, CancellationToken ct)
    {
        await using (var probe = new FakeModel())
        {
            var service = new Uri("https://api.deepseek.com/v1");
            Check(ModelConnection.ToolOptionsFor(new Uri("https://api.deepseek.com.example.org")) is null &&
                ModelConnection.ToolOptionsFor(new Uri(probe.Endpoint)) is null, "custom services do not receive provider-only options");
            using var client = new OpenAI.Chat.ChatClient("deepseek-flash", new System.ClientModel.ApiKeyCredential("local-test-key"),
                new OpenAI.OpenAIClientOptions { Endpoint = new Uri(probe.Endpoint) }).AsIChatClient();
            probe.EnqueueText("ok");
            var options = new ChatOptions { RawRepresentationFactory = ModelConnection.ToolOptionsFor(service),
                Tools = [AIFunctionFactory.Create(() => "sample", "example")] };
            await foreach (var _ in client.GetStreamingResponseAsync("test", options, ct)) { }
            using var payload = JsonDocument.Parse(probe.Requests.Single());
            Check(payload.RootElement.GetProperty("thinking").GetProperty("type").GetString() == "disabled" &&
                payload.RootElement.GetProperty("tools").GetArrayLength() == 1, "DeepSeek tool requests use non-thinking mode");
            probe.AssertHealthy();
        }
        var store = new PlatformStore(Path.Combine(root, "platform-cache"));
        var profile = new AgentProfile { Name = "General Agent", Endpoint = model.Endpoint, Model = "fake-model",
            KeyEnvironmentVariable = keyName, WorkspaceRoot = root, ScriptsDirectory = root, Files = true, Terminal = true,
            FileMemory = true, Skills = true,
            Compaction = true, ContextTokens = 8192, OutputTokens = 1024 };
    Directory.CreateDirectory(Path.Combine(root, profile.MemoryDirectory));
    Directory.CreateDirectory(Path.Combine(root, profile.SkillsDirectory));
    File.WriteAllText(Path.Combine(root, profile.SkillsDirectory, "SKILL.md"), "local-skill-approved-payload");
        store.SaveProfiles([profile, profile with { Id = Guid.NewGuid(), Name = "Second Agent" }]);
        Check(store.LoadProfiles().Count == 2, "multiple persistent profiles");
        Check(!File.ReadAllText(Path.Combine(store.Root, "profiles.json")).Contains("local-test-key"), "profiles contain no API secret");
        using (var smallKey = JsonDocument.Parse("{\"stateBag\":{\"a\":\"a\"}}"))
        {
            var scrubbed = PlatformStore.RedactState(smallKey.RootElement, "a");
            Check(scrubbed.GetProperty("stateBag").GetProperty("a").GetString() == "[REDACTED API KEY]", "secret redaction preserves structural JSON keys");
        }
        try { store.SaveProfiles([profile with { Instructions = "local-test-key" }]); throw new Exception("FAIL: secret persisted in instructions"); }
        catch (InvalidOperationException) { }
        try { store.SaveProfiles([profile with { KeyEnvironmentVariable = "sk-secret-value" }]); throw new Exception("FAIL: key accepted instead of variable"); }
        catch (ArgumentException) { }
        HarnessSettings Settings(AgentProfile p) => new(p.Endpoint, p.Model, p.KeyEnvironmentVariable, p.ScriptsDirectory, p);
        StoredConversation stored;
        using (var first = new HarnessWorkspace(Settings(profile), output.Enqueue))
        {
            await first.InitializeAsync(ct);
            var initialState = await first.SerializeAsync(ct);
            Check(initialState.GetProperty("stateBag").GetProperty("AgentModeProvider")
                .GetProperty("currentMode").GetString() == "execute", "new Harness sessions default to execute mode");
            await first.SetModeAsync("execute", ct);
            model.EnqueueText("persistent answer");
            await first.SendAsync("remember platypus-42", cancellationToken: ct);
            stored = new StoredConversation { ProfileId = profile.Id, Binding = profile.Binding, Name = "Context",
                Transcript = "remember platypus-42", Log = "local-test-key", Session = await first.SerializeAsync(ct) };
        Check(stored.Session.GetProperty("stateBag").GetProperty("AgentModeProvider").GetProperty("currentMode").GetString() == "execute", "real external Harness mode switch persisted");
            store.Save(stored);
        }
        Check(store.Load(stored.Id).Log == "[REDACTED API KEY]", "credential redacted from local task cache");
        Check(store.Search("PLATYPUS", profile.Id).Count == 1, "persistent case-insensitive transcript search");
        store.Rename(stored.Id, "Renamed");
        Check(store.Search("Renamed", profile.Id).Count == 1, "rename persisted");
        stored = store.Load(stored.Id);
        foreach (var mismatch in new[] { profile with { Model = "another-model" }, profile with { Id = Guid.NewGuid() }, profile with { Files = false } })
        {
            try { PlatformStore.ValidateBinding(stored, mismatch); throw new Exception("FAIL: binding mismatch accepted"); }
            catch (InvalidOperationException) { }
        }
        var marker = Path.Combine(root, "platform-write.txt");
        HarnessApproval oldApproval;
        using (var resumed = new HarnessWorkspace(Settings(profile), output.Enqueue))
        {
            await resumed.RestoreAsync(stored, profile, ct);
            model.EnqueueText("context resumed");
            await resumed.SendAsync("what did I say?", cancellationToken: ct);
            Check(model.Requests.Last().Contains("remember platypus-42") && model.Requests.Last().Contains("persistent answer"), "real deserialized AgentSession restores context");
            model.EnqueueTool("write_workspace_file", new { path = "platform-write.txt", content = "not-auto-run" });
            var result = await resumed.SendAsync("write a file", cancellationToken: ct);
            oldApproval = result.Approvals.Single();
            Check(!File.Exists(marker), "generic file write individually approved");
            stored = stored with { Session = await resumed.SerializeAsync(ct), UnsafeToResume = true };
            store.Save(stored);
        }
        using (var restoredApproval = new HarnessWorkspace(Settings(profile), output.Enqueue))
        {
            await restoredApproval.RestoreAsync(store.Load(stored.Id), profile, ct);
            Check(restoredApproval.PendingApprovals.Count == 0 && !File.Exists(marker), "pending approval never reconstructed as a grant");
            try { await restoredApproval.DecideAsync(oldApproval.Id, true, cancellationToken: ct); throw new Exception("FAIL: replayed stale approval"); }
            catch (InvalidOperationException) { }
            model.EnqueueText("old authorization rejected");
            await restoredApproval.SendAsync("continue without executing old requests", cancellationToken: ct);
            Check(!File.Exists(marker), "resumed approval binding rejects old request without execution");
            Check(model.Requests.Last().Contains("reject", StringComparison.OrdinalIgnoreCase) ||
                model.Requests.Last().Contains("declin", StringComparison.OrdinalIgnoreCase), "framework records old approval rejection");
            model.EnqueueTool("write_workspace_file", new { path = "platform-write.txt", content = "approved-content" });
            var approval = (await restoredApproval.SendAsync("write", cancellationToken: ct)).Approvals.Single();
            model.EnqueueText("done");
            await restoredApproval.DecideAsync(approval.Id, true, cancellationToken: ct);
            Check(File.ReadAllText(marker) == "approved-content", "approved file write executes once");
            await File.WriteAllTextAsync(marker, "local-read-only-payload", ct);
            try { await restoredApproval.DecideAsync(approval.Id, true, cancellationToken: ct); throw new Exception("FAIL: approval replay"); }
            catch (InvalidOperationException) { }
            model.EnqueueTool("read_workspace_file", new { path = "platform-write.txt" });
            approval = (await restoredApproval.SendAsync("read", cancellationToken: ct)).Approvals.Single();
            Check(approval.Details.Contains("传输"), "local file upload consent explicit");
            model.EnqueueText("declined file");
            await restoredApproval.DecideAsync(approval.Id, false, cancellationToken: ct);
            Check(!model.Requests.Last().Contains("local-read-only-payload"), "read rejection does not transmit local contents");
            model.EnqueueTool("read_workspace_file", new { path = "platform-write.txt" });
            approval = (await restoredApproval.SendAsync("read now", cancellationToken: ct)).Approvals.Single();
            model.EnqueueText("read done");
            await restoredApproval.DecideAsync(approval.Id, true, cancellationToken: ct);
            Check(model.Requests.Last().Contains("local-read-only-payload"), "individually approved read transmits file");
            model.EnqueueTool("write_workspace_file", new { path = "platform-write.txt", content = "should-not-write" });
            approval = (await restoredApproval.SendAsync("write changed", cancellationToken: ct)).Approvals.Single();
            await File.WriteAllTextAsync(marker, "external-change", ct);
            model.EnqueueText("blocked changed file");
            await restoredApproval.DecideAsync(approval.Id, true, cancellationToken: ct);
            Check(File.ReadAllText(marker) == "external-change", "changed file invalidates approval hash");
            using (var schemaRequest = JsonDocument.Parse(model.Requests.Last()))
            {
                var nativeRead = schemaRequest.RootElement.GetProperty("tools").EnumerateArray().Single(t =>
                    t.GetProperty("function").GetProperty("name").GetString() == "file_access_read").GetProperty("function").GetProperty("parameters");
                var nativeArgs = nativeRead.GetProperty("properties").EnumerateObject().ToDictionary(p => p.Name, _ => "platform-write.txt");
                await File.WriteAllTextAsync(marker, "native-harness-read-payload", ct);
                model.EnqueueTool("file_access_read", nativeArgs);
                approval = (await restoredApproval.SendAsync("native harness file read", cancellationToken: ct)).Approvals.Single();
                Check(!model.Requests.Last().Contains("native-harness-read-payload"), "native file read waits for transmission approval");
                model.EnqueueText("native read done");
                await restoredApproval.DecideAsync(approval.Id, true, cancellationToken: ct);
                Check(model.Requests.Last().Contains("native-harness-read-payload"), "real Harness FileAccessProvider approved read");
            }
            model.EnqueueTool("write_memory_file", new { path = "remember.txt", content = "memory-persisted-value" });
            approval = (await restoredApproval.SendAsync("save explicit memory", cancellationToken: ct)).Approvals.Single();
            Check(!File.Exists(Path.Combine(root, profile.MemoryDirectory, "remember.txt")), "memory write requires approval");
            model.EnqueueText("memory saved");
            await restoredApproval.DecideAsync(approval.Id, true, cancellationToken: ct);
            Check(File.ReadAllText(Path.Combine(root, profile.MemoryDirectory, "remember.txt")) == "memory-persisted-value", "approved workspace memory persists");
            model.EnqueueTool("read_skill_file", new { path = "SKILL.md" });
            approval = (await restoredApproval.SendAsync("load specific skill", cancellationToken: ct)).Approvals.Single();
            Check(!model.Requests.Last().Contains("local-skill-approved-payload"), "skills never scanned/transmitted automatically");
            model.EnqueueText("skill read");
            await restoredApproval.DecideAsync(approval.Id, true, cancellationToken: ct);
            Check(model.Requests.Last().Contains("local-skill-approved-payload"), "specific skill transmission approved");
            if (OperatingSystem.IsWindows())
            {
                model.EnqueueTool("run_terminal", new { command = "Write-Output 'terminal-local-only'" });
                approval = (await restoredApproval.SendAsync("terminal", cancellationToken: ct)).Approvals.Single();
                model.EnqueueText("terminal done");
                await restoredApproval.DecideAsync(approval.Id, true, cancellationToken: ct);
                Check(output.Any(s => s.Contains("terminal-local-only")) && model.Requests.Any(s =>
                {
                    using var request = JsonDocument.Parse(s);
                    return request.RootElement.GetProperty("messages").EnumerateArray().Any(m =>
                        m.GetProperty("role").GetString() == "tool" && m.GetRawText().Contains("terminal-local-only"));
                }),
                    "approved terminal output is returned in tool result");
                var started = Path.Combine(root, "terminal-started");
                model.EnqueueTool("run_terminal", new { command = "Set-Content (Join-Path (Get-Location) 'terminal-started') 'ok'; Start-Sleep -Seconds 30; Set-Content (Join-Path (Get-Location) 'terminal-finished') 'bad'" });
                approval = (await restoredApproval.SendAsync("cancel terminal", cancellationToken: ct)).Approvals.Single();
                var running = restoredApproval.DecideAsync(approval.Id, true, cancellationToken: ct);
                try
                {
                    await WaitForFileAsync(started, ct);
                    restoredApproval.Cancel();
                    await ExpectCancellationAsync(running, "cancel generic terminal");
                    Check(!File.Exists(Path.Combine(root, "terminal-finished")), "cancelled terminal cannot finish");
                }
                finally { restoredApproval.Cancel(); try { await running; } catch (OperationCanceledException) { } }
            }
        }
        foreach (var path in new[] { ".." + Path.DirectorySeparatorChar + "escape.txt", Path.Combine(root, "absolute.txt") })
        {
            try { WorkspaceBoundary.Resolve(root, path); throw new Exception("FAIL: workspace escape accepted"); }
            catch (Exception ex) when (ex is UnauthorizedAccessException or ArgumentException) { }
        }
        var link = Path.Combine(root, "junction-check");
        try
        {
            if (OperatingSystem.IsWindows())
            {
                using var process = System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("cmd.exe")
                {
                    Arguments = $"/c mklink /J \"{link}\" \"{store.Root}\"", UseShellExecute = false, CreateNoWindow = true,
                    RedirectStandardOutput = true, RedirectStandardError = true
                })!;
                await process.WaitForExitAsync(ct);
                Check(process.ExitCode == 0, "test junction creation");
            }
            else Directory.CreateSymbolicLink(link, store.Root);
            try { WorkspaceBoundary.Resolve(root, Path.Combine("junction-check", "profiles.json")); throw new Exception("FAIL: symlink escape accepted"); }
            catch (UnauthorizedAccessException) { }
            #pragma warning disable MAAI001
            var nativeStore = new Microsoft.Agents.AI.FileSystemAgentFileStore(root);
            #pragma warning restore MAAI001
            try { await nativeStore.ReadAsync(Path.Combine("junction-check", "profiles.json"), ct); throw new Exception("FAIL: native file store symlink escape"); }
            catch (ArgumentException) { }
            try { await nativeStore.ReadAsync(".." + Path.DirectorySeparatorChar + "escape.txt", ct); throw new Exception("FAIL: native file store traversal"); }
            catch (ArgumentException) { }
        }
        finally { if (Directory.Exists(link)) Directory.Delete(link); }
        Check(!TaskCatalog.Get("linux-package").Supports(NativeHost.Windows, "linux-x64"), "Linux packaging rejects Windows hosts");
        Check(TaskCatalog.Get("linux-package").Supports(NativeHost.Linux, "linux-arm64"), "Linux arm64 catalog");
        Check(!TaskCatalog.Get("linux-package").Supports(NativeHost.MacOS, "linux-x64"), "Linux wrapper rejects macOS");
        Check(TaskCatalog.Get("macos-package").Supports(NativeHost.MacOS, "osx-arm64") &&
            !TaskCatalog.Get("macos-package").Supports(NativeHost.Windows, "osx-arm64"), "macOS native host restriction");
        Check(!TaskCatalog.Get("marketserver").Supports(NativeHost.Windows, "linux-x64"), "MarketServer cross-AOT not falsely supported");
        if (OperatingSystem.IsWindows())
        {
            try { TaskCatalog.Get("macos-package").Prepare(new PluginRequest("macos-package", root, "osx-arm64", "1.0.0", "1.0.1", "")); throw new Exception("FAIL: macOS work started on Windows"); }
            catch (PlatformNotSupportedException) { }
            var scripts = Path.Combine(root, "win-package"); Directory.CreateDirectory(scripts);
            File.WriteAllText(Path.Combine(scripts, "publish-upgrade-package-win-x64.ps1"), "exit 0");
            File.WriteAllText(Path.Combine(scripts, "publish-config.json"), JsonSerializer.Serialize(new { RootDirectory = root }));
            var injection = "https://host/'; Write-Output 'injected";
            var command = TaskCatalog.Get("windows-package").Prepare(new PluginRequest("windows-package", root, "win-x64", "1.0.0", "1.0.1", injection, Upgrade: SampleUpgrade()));
            var hostIndex = command.Arguments.ToList().IndexOf("-OssHost");
            Check(hostIndex >= 0 && command.Arguments.ElementAtOrDefault(hostIndex + 1) == injection &&
                command.Arguments.Count(arg => arg == injection) == 1 && !command.Arguments.Contains("-Command"),
                "plugin parameters use argument boundaries, not shell interpolation");
            var aotIndex = command.Arguments.ToList().IndexOf("-PublishAot");
            Check(aotIndex >= 0 && command.Arguments[aotIndex + 1] == "true", "manual packaging defaults to Native AOT");
            var nonAotCommand = TaskCatalog.Get("windows-package").Prepare(new PluginRequest("windows-package", root, "win-x64", "1.0.0", "1.0.1", "", PublishAot: false, Upgrade: SampleUpgrade()));
            aotIndex = nonAotCommand.Arguments.ToList().IndexOf("-PublishAot");
            Check(aotIndex >= 0 && nonAotCommand.Arguments[aotIndex + 1] == "false", "manual packaging forwards the non-AOT selection");
            try { TaskCatalog.Get("linux-package").Prepare(new PluginRequest("linux-package", root, "linux-x64", "1.0.0", "1.0.1", "")); throw new Exception("FAIL: Linux packaging started on Windows"); }
            catch (PlatformNotSupportedException) { }
        }
        store.Delete(stored.Id);
        Check(store.Search("", profile.Id).Count == 0, "session deletion persisted");
        Check(!Directory.EnumerateFiles(store.Root, "*.writing").Any(), "atomic cache staging files cleaned");
        var unsupported = stored with { Id = Guid.NewGuid(), Version = 99 };
        store.Save(unsupported);
        try { store.Load(unsupported.Id); throw new Exception("FAIL: unknown cache version accepted"); }
        catch (InvalidDataException) { }
        store.Delete(unsupported.Id);
        var uiStore = new PlatformStore(Path.Combine(root, "ui-cache"));
        uiStore.SaveProfiles([profile], profile.Id);
        var ui = new AgentWorkspaceViewModel(uiStore);
        Check(ui.Endpoint == profile.Endpoint && ui.SelectedProfile?.Id == profile.Id, "startup loads last configured profile without re-entry");
        await ui.InitializeOnStartupAsync();
        Check(ui.CanSend && ui.CanType && ui.CanEditSettings && ui.IsConnected && ui.Sessions.Count == 0,
            "startup initializes an editable conversation without creating an empty history item");
        Check(ui.ModeText == "自动执行", "startup uses execute mode (shown as " + ui.ModeText + ")");
        ui.Input = "first UI question";
        model.EnqueueText("first UI answer");
        // This console fixture has no Avalonia main loop. Pump the streaming and save
        // callbacks on the dispatcher owner until the turn completes, with a deadline.
        var dispatcher = Dispatcher.UIThread;
        using (var sendTimeout = CancellationTokenSource.CreateLinkedTokenSource(ct))
        {
            sendTimeout.CancelAfter(TimeSpan.FromSeconds(10));
            var send = ui.SendCommand.ExecuteAsync(null);
            while (!send.IsCompleted)
            {
                sendTimeout.Token.ThrowIfCancellationRequested();
                dispatcher.RunJobs();
                Thread.Sleep(5);
            }
            await send;
        }
        Check(ui.IsConnected && ui.Sessions.Count == 1 && ui.Sessions.Single().Name == "first UI question",
            "first UI question creates the titled persistent conversation");
        await ui.DisconnectCommand.ExecuteAsync(null);
        Check(!ui.IsConnected && ui.Sessions.Count == 1, "UI disconnect retains history");
        ui.SelectedSession = ui.Sessions.Single();
        var uiSessionId = ui.SelectedSession.Id;
        ui.Model = "changed-model";
        ui.SaveProfileCommand.Execute(null);
        ui.SelectedSession = ui.Sessions.Single();
        await ui.RestoreSessionCommand.ExecuteAsync(null);
        Check(!ui.IsConnected && ui.Status.Contains("绑定"), "UI rejects wrong-model history restore before network");
        ui.Model = profile.Model;
        ui.SaveProfileCommand.Execute(null);
        ui.SelectedSession = ui.Sessions.Single();
        await ui.RestoreSessionCommand.ExecuteAsync(null);
        Check(ui.IsConnected && ui.Sessions.Single().Id == uiSessionId, "UI selection restores same persisted session");
        Check(await ui.CloseAsync(), "window close cancels and safely persists session");
        StoredConversation partialApprovalSession;
        using (var batch = new HarnessWorkspace(Settings(profile), output.Enqueue))
        {
            await batch.InitializeAsync(ct);
            model.EnqueueTools(("write_workspace_file", new { path = "batch-first.txt", content = "one" }),
                ("write_workspace_file", new { path = "batch-second.txt", content = "two" }));
            var approvals = (await batch.SendAsync("two separately approved writes", cancellationToken: ct)).Approvals;
            Check(approvals.Count == 2, "multiple independent approval requests");
            var undecided = await batch.DecideAsync(approvals[0].Id, true, cancellationToken: ct);
            Check(undecided.Approvals.Count == 1 && !File.Exists(Path.Combine(root, "batch-first.txt")), "partial approval does not execute batch");
            partialApprovalSession = new StoredConversation { ProfileId = profile.Id, Binding = profile.Binding,
                Session = await batch.SerializeAsync(ct), UnsafeToResume = true };
            store.Save(partialApprovalSession);
        }
        using (var restoredBatch = new HarnessWorkspace(Settings(profile), output.Enqueue))
        {
            await restoredBatch.RestoreAsync(store.Load(partialApprovalSession.Id), profile, ct);
            model.EnqueueText("old batch denied");
            await restoredBatch.SendAsync("continue chat only", cancellationToken: ct);
            Check(!File.Exists(Path.Combine(root, "batch-first.txt")) && !File.Exists(Path.Combine(root, "batch-second.txt")),
                "restart never replays even previously approved partial batch");
        }
        store.Delete(partialApprovalSession.Id);
        var backgroundProfile = profile with { Id = Guid.NewGuid(), BackgroundResearch = true, Compaction = false };
        await using (var background = new HarnessWorkspace(Settings(backgroundProfile), output.Enqueue))
        {
            await background.InitializeAsync(ct);
            model.EnqueueText("background configured");
            await background.SendAsync("show available delegation", cancellationToken: ct);
            using var request = JsonDocument.Parse(model.Requests.Last());
            var schema = request.RootElement.GetProperty("tools").EnumerateArray().Single(t =>
                t.GetProperty("function").GetProperty("name").GetString() == "background_agents_start_task").GetProperty("function").GetProperty("parameters");
            var args = new Dictionary<string, string>();
            foreach (var prop in schema.GetProperty("properties").EnumerateObject())
                args[prop.Name] = prop.Name.Contains("agent", StringComparison.OrdinalIgnoreCase) ? "Researcher" : "Reason about two plus two without tools.";
            model.EnqueueTool("background_agents_start_task", args);
            model.EnqueueText("background reasoning finished");
            model.EnqueueText("background reasoning finished");
            await background.SendAsync("delegate reasoning to Researcher", cancellationToken: ct);
            while (background.HasBackgroundWork) await Task.Delay(20, ct);
            var backgroundState = await background.SerializeAsync(ct);
            Check(backgroundState.GetRawText().Contains("background reasoning finished"), "actual named background agent completes");
            Check(model.Requests.Any(r =>
            {
                using var data = JsonDocument.Parse(r);
                return data.RootElement.GetProperty("messages").EnumerateArray().Any(m =>
                    m.GetProperty("role").GetString() == "system" && m.GetRawText().Contains("reasoning-only")) &&
                    (!data.RootElement.TryGetProperty("tools", out var tools) || tools.GetArrayLength() == 0);
            }), "background agent has no external side-effect tools");
            await background.StopBackgroundAsync();
            Check(!background.HasBackgroundWork, "background runtime released before shutdown");
        }
        Console.WriteLine("PASS: profiles, real context restore, CRUD/search, binding, approval replay/denial, files, terminal, boundary and host catalog");
    }

static async Task CheckHarnessAsync(HarnessWorkspace workspace, FakeModel model, ConcurrentQueue<string> output, string root, CancellationToken ct)
{
    var marker = Path.Combine(root, "executed.txt");
    async Task<HarnessApproval> RequestApprovalAsync()
    {
        model.EnqueueTool();
        var result = await workspace.SendAsync("run upgrade", cancellationToken: ct);
        Check(result.Approvals.Count == 1 && workspace.State == HarnessState.AwaitingApproval, "approval required");
        Check(result.Approvals[0].PublishRootDirectory == root, "approval displays configured root");
        Check(!File.Exists(marker), "no execution before approval");
        return result.Approvals[0];
    }

    var approval = await RequestApprovalAsync();
    model.EnqueueText("rejected");
    await workspace.DecideAsync(approval.Id, false, cancellationToken: ct);
    Check(!File.Exists(marker) && workspace.State == HarnessState.Ready, "rejection does not execute");

    approval = await RequestApprovalAsync();
    model.EnqueueText("done");
    await workspace.DecideAsync(approval.Id, true, cancellationToken: ct);
    Check(File.ReadAllText(marker) == "optional|" + SampleUpgrade().Description, "旧版 Windows 任务应透传本次升级信息");
    Check(output.Any(s => s.Contains("local-only-secret")), "script output captured locally");
    Check(!model.Requests.Any(s => s.Contains("local-only-secret")), "script output not sent to model");
    File.Delete(marker);

    approval = await RequestApprovalAsync();
    await File.WriteAllTextAsync(Path.Combine(root, "publish-config.json"), JsonSerializer.Serialize(new { RootDirectory = root, changed = true }), ct);
    model.EnqueueText("blocked");
    await workspace.DecideAsync(approval.Id, true, cancellationToken: ct);
    Check(!File.Exists(marker) && output.Any(s => s.Contains("changed after approval")), "changed configuration blocks execution");
    Check(model.Requests.Last().Contains("Execution failed"), "blocked execution reports failure to model");

    approval = await RequestApprovalAsync();
    await WriteScriptAsync(root, "Set-Content -Path (Join-Path $PSScriptRoot 'executed.txt') -Value 'unexpected'\nexit 0", ct);
    model.EnqueueText("blocked script");
    await workspace.DecideAsync(approval.Id, true, cancellationToken: ct);
    Check(!File.Exists(marker), "changed script blocks execution");
    Check(model.Requests.Last().Contains("Execution failed"), "changed script reports failure to model");

    await WriteScriptAsync(root, "Write-Output 'failure-output'\nexit 7", ct);
    approval = await RequestApprovalAsync();
    model.EnqueueText("failed");
    await workspace.DecideAsync(approval.Id, true, cancellationToken: ct);
    Check(output.Any(s => s.Contains("退出代码 7")), "nonzero exit reported locally");
    Check(model.Requests.Last().Contains("Execution failed") && !model.Requests.Any(s => s.Contains("failure-output")), "nonzero exit reports failure without logs");

    approval = await RequestApprovalAsync();
    workspace.Cancel();
    Check(workspace.State == HarnessState.Cancelled && workspace.PendingApprovals.Count == 0 && !File.Exists(marker), "cancel pending approval");
    await workspace.ResetAsync(ct);

    await WriteScriptAsync(root, "Set-Content -Path (Join-Path $PSScriptRoot 'cancel-started') -Value 'started'\nStart-Sleep -Seconds 30\nSet-Content -Path (Join-Path $PSScriptRoot 'cancel-finished') -Value 'finished'", ct);
    approval = await RequestApprovalAsync();
    var running = workspace.DecideAsync(approval.Id, true, cancellationToken: ct);
    try
    {
        await WaitForFileAsync(Path.Combine(root, "cancel-started"), ct);
        workspace.Cancel();
        await ExpectCancellationAsync(running, "cancel running script");
        Check(workspace.State == HarnessState.Cancelled && !File.Exists(Path.Combine(root, "cancel-finished")), "cancel terminates script");
    }
    finally
    {
        workspace.Cancel();
        try { await running; } catch (OperationCanceledException) { }
    }
    model.EnqueueText("continued after stopped task");
    var continued = await workspace.SendAsync("continue after stopping task", cancellationToken: ct);
    Check(continued.Text.Contains("continued after stopped task") && workspace.State == HarnessState.Ready &&
        !File.Exists(Path.Combine(root, "cancel-finished")), "cancelled task session accepts a follow-up message without resuming the cancelled task");
    Check(!model.Requests.Any(s => s.Contains("local-only-secret") || s.Contains("failure-output")), "no script logs sent in later requests");
    Console.WriteLine("PASS: Harness approvals, isolation, failures and cancellation");
}

static Task WriteScriptAsync(string root, string body, CancellationToken ct) =>
    File.WriteAllTextAsync(Path.Combine(root, "upgrade-win-x64.ps1"), "param($CurrentVersion,$NextVersion,$OssHost)\n" + body, ct);

static async Task WaitForFileAsync(string path, CancellationToken ct)
{
    using var deadline = CancellationTokenSource.CreateLinkedTokenSource(ct);
    deadline.CancelAfter(TimeSpan.FromSeconds(15));
    while (!File.Exists(path)) await Task.Delay(50, deadline.Token);
}

static async Task ExpectCancellationAsync(Task task, string name)
{
    try { await task; }
    catch (OperationCanceledException) { return; }
    throw new InvalidOperationException("FAIL: " + name);
}

static async Task CheckGateAsync(string root, CancellationToken ct)
{
    var firstScript = Path.Combine(root, "gate-first.ps1");
    var secondScript = Path.Combine(root, "gate-second.ps1");
    var cancelledScript = Path.Combine(root, "gate-cancelled.ps1");
    await File.WriteAllTextAsync(firstScript, "param($CurrentVersion,$NextVersion,$OssHost)\nSet-Content (Join-Path $PSScriptRoot 'gate-first-started') 'started'\nfor ($i = 0; $i -lt 400; $i++) { if (Test-Path (Join-Path $PSScriptRoot 'gate-release')) { exit 0 }; Start-Sleep -Milliseconds 50 }\nexit 9", ct);
    await File.WriteAllTextAsync(secondScript, "param($CurrentVersion,$NextVersion,$OssHost)\nSet-Content (Join-Path $PSScriptRoot 'gate-second-started') 'started'\nexit 0", ct);
    await File.WriteAllTextAsync(cancelledScript, "param($CurrentVersion,$NextVersion,$OssHost)\nSet-Content (Join-Path $PSScriptRoot 'gate-cancelled-started') 'started'\nexit 0", ct);
    using var stop = CancellationTokenSource.CreateLinkedTokenSource(ct);
    using var waiting = CancellationTokenSource.CreateLinkedTokenSource(ct);
    var progress = new SyncProgress();
    Task<int> Run(string script, CancellationToken token) => new PowerShellTaskRunner().RunAsync(script, "1.0.0", "1.0.1", "", progress, token);
    var first = Run(firstScript, stop.Token);
    Task<int>? second = null;
    Task<int>? cancelled = null;
    try
    {
        await WaitForFileAsync(Path.Combine(root, "gate-first-started"), ct);
        second = Run(secondScript, stop.Token);
        cancelled = Run(cancelledScript, waiting.Token);
        await Task.Delay(750, ct);
        Check(!second.IsCompleted && !File.Exists(Path.Combine(root, "gate-second-started")), "global gate prevents concurrent tasks");
        waiting.Cancel();
        await ExpectCancellationAsync(cancelled.WaitAsync(TimeSpan.FromSeconds(5), ct), "cancel while waiting for gate");
        Check(!File.Exists(Path.Combine(root, "gate-cancelled-started")), "cancelled waiter did not execute");
        await File.WriteAllTextAsync(Path.Combine(root, "gate-release"), "release", ct);
        Check(await first == 0 && await second == 0, "gate releases and next task succeeds");
        Check(File.Exists(Path.Combine(root, "gate-second-started")) && !File.Exists(Path.Combine(root, "gate-cancelled-started")), "only noncancelled waiter executes");
    }
    finally
    {
        stop.Cancel();
        waiting.Cancel();
        foreach (var task in new[] { first, second, cancelled }.Where(t => t is not null))
        {
            try { await task!; } catch (OperationCanceledException) { }
        }
    }
    Console.WriteLine("PASS: global PowerShell gate and waiting cancellation");
}

static void Check(bool condition, string name)
{
    if (!condition) throw new InvalidOperationException("FAIL: " + name);
}

sealed class CollectingProgress : IProgress<string>
{
    private readonly ConcurrentQueue<string> _chunks = new();
    public string Text => string.Concat(_chunks);
    public void Report(string value) => _chunks.Enqueue(value);
}

sealed class SyncProgress : IProgress<string>
{
    public void Report(string value) { }
}

sealed class MockSearch : IAsyncDisposable
{
    private readonly HttpListener _listener = new();
    private readonly CancellationTokenSource _stop = new();
    private readonly Task _server;
    private readonly ConcurrentQueue<string> _requests = new();
    public IReadOnlyCollection<string> Requests => _requests.ToArray();
    public string Endpoint { get; }
    public string Mode { get; set; } = "success";
    public MockSearch()
    {
        var socket = new TcpListener(IPAddress.Loopback, 0);
        socket.Start();
        var port = ((IPEndPoint)socket.LocalEndpoint).Port;
        socket.Stop();
        Endpoint = $"http://127.0.0.1:{port}/search";
        _listener.Prefixes.Add($"http://127.0.0.1:{port}/");
        _listener.Start();
        _server = ServeAsync();
    }
    private async Task ServeAsync()
    {
        while (!_stop.IsCancellationRequested)
        {
            HttpListenerContext context;
            try { context = await _listener.GetContextAsync(); }
            catch (Exception ex) when (_stop.IsCancellationRequested && ex is HttpListenerException or ObjectDisposedException) { break; }
            catch (ObjectDisposedException) when (_stop.IsCancellationRequested) { break; }
            _requests.Enqueue(context.Request.RawUrl + "\n" + context.Request.Headers);
            try
            {
                if (Mode == "delay") await Task.Delay(30000, _stop.Token);
                context.Response.StatusCode = Mode == "failure" ? 503 : Mode == "redirect" ? 302 : 200;
                if (Mode == "redirect") context.Response.RedirectLocation = Endpoint + "/redirect-target";
                context.Response.ContentType = "application/json";
                var body = Mode is "oversize" or "chunked-oversize" ? new string('x', 262145) : Mode == "badjson" ? "{bad-json" :
                    JsonSerializer.Serialize(new { results = new[] { new { title = "mock-title", url = Endpoint + "/citation-only",
                        content = "mock-snippet", engine = "mock-engine" } } });
                var bytes = Encoding.UTF8.GetBytes(body);
                if (Mode == "chunked-oversize") context.Response.SendChunked = true;
                else context.Response.ContentLength64 = bytes.Length;
                await context.Response.OutputStream.WriteAsync(bytes, _stop.Token);
            }
            catch (Exception ex) when (ex is OperationCanceledException or HttpListenerException or IOException or ObjectDisposedException) { }
            finally
            {
                try { context.Response.Close(); }
                catch (Exception ex) when (ex is HttpListenerException or ObjectDisposedException) { }
            }
        }
    }
    public async ValueTask DisposeAsync()
    {
        _stop.Cancel(); _listener.Close();
        try { await _server; } finally { _stop.Dispose(); }
    }
}

sealed class FakeModel : IAsyncDisposable
{
    public string? ExpectedApiKey { get; init; }
    public bool CorrectAuthorization { get; private set; } = true;
    private readonly HttpListener listener = new();
    private readonly ConcurrentQueue<string[]> replies = new();
    private readonly ConcurrentQueue<string> requests = new();
    private readonly CancellationTokenSource stop = new();
    private readonly Task server;
    public string Endpoint { get; }
    public IReadOnlyCollection<string> Requests => requests.ToArray();

    public FakeModel()
    {
        var socket = new TcpListener(IPAddress.Loopback, 0);
        socket.Start();
        var port = ((IPEndPoint)socket.LocalEndpoint).Port;
        socket.Stop();
        Endpoint = $"http://127.0.0.1:{port}/v1/";
        listener.Prefixes.Add($"http://127.0.0.1:{port}/");
        listener.Start();
        server = ServeAsync();
    }

    public void EnqueueText(params string[] chunks) => replies.Enqueue(chunks.Select((text, index) => Chunk(new { role = index == 0 ? "assistant" : null, content = text }, null)).Append(Chunk(new { }, "stop")).Append("data: [DONE]\n\n").ToArray());

    public void EnqueueTool()
    {
        var delta = new { role = "assistant", tool_calls = new[] { new { index = 0, id = "call_" + Guid.NewGuid().ToString("N"), type = "function", function = new { name = "run_packaging_task", arguments = JsonSerializer.Serialize(new { task = "upgrade", currentVersion = "1.0.0", nextVersion = "1.0.1", ossHost = "" }) } } } };
        replies.Enqueue([Chunk(delta, null), Chunk(new { }, "tool_calls"), "data: [DONE]\n\n"]);
    }
    public void EnqueueTool(string name, object arguments, string? preamble = null)
    {
        var delta = new { role = "assistant", tool_calls = new[] { new { index = 0, id = "call_" + Guid.NewGuid().ToString("N"),
            type = "function", function = new { name, arguments = JsonSerializer.Serialize(arguments) } } } };
        replies.Enqueue(preamble is null
            ? [Chunk(delta, null), Chunk(new { }, "tool_calls"), "data: [DONE]\n\n"]
            : [Chunk(new { role = "assistant", content = preamble }, null), Chunk(delta, null), Chunk(new { }, "tool_calls"), "data: [DONE]\n\n"]);
    }
    public void EnqueueTools(params (string Name, object Arguments)[] calls)
    {
        var delta = new { role = "assistant", tool_calls = calls.Select((call, index) => new { index,
            id = "call_" + Guid.NewGuid().ToString("N"), type = "function",
            function = new { name = call.Name, arguments = JsonSerializer.Serialize(call.Arguments) } }).ToArray() };
        replies.Enqueue([Chunk(delta, null), Chunk(new { }, "tool_calls"), "data: [DONE]\n\n"]);
    }

    public void AssertHealthy()
    {
        if (server.IsFaulted) throw new InvalidOperationException("Fake model failed", server.Exception);
        if (!replies.IsEmpty) throw new InvalidOperationException("Unused fake model replies");
    }

    private async Task ServeAsync()
    {
        while (!stop.IsCancellationRequested)
        {
            HttpListenerContext context;
            try { context = await listener.GetContextAsync(); }
            catch (HttpListenerException) when (stop.IsCancellationRequested) { break; }
            catch (ObjectDisposedException) when (stop.IsCancellationRequested) { break; }
            using var reader = new StreamReader(context.Request.InputStream);
            if (ExpectedApiKey is not null && context.Request.Headers["Authorization"] != "Bearer " + ExpectedApiKey)
                CorrectAuthorization = false;
            requests.Enqueue(await reader.ReadToEndAsync());
            if (!replies.TryDequeue(out var reply))
            {
                context.Response.StatusCode = 500;
                context.Response.Close();
                throw new InvalidOperationException("Unexpected model request");
            }
            using var requestData = JsonDocument.Parse(requests.Last());
            if (!requestData.RootElement.TryGetProperty("stream", out var streaming) || !streaming.GetBoolean())
            {
                var text = new StringBuilder();
                foreach (var chunk in reply.Where(s => !s.Contains("[DONE]")))
                {
                    using var parsed = JsonDocument.Parse(chunk["data: ".Length..].Trim());
                    var delta = parsed.RootElement.GetProperty("choices")[0].GetProperty("delta");
                    if (delta.TryGetProperty("content", out var content)) text.Append(content.GetString());
                }
                context.Response.ContentType = "application/json";
                var body = JsonSerializer.Serialize(new { id = "chatcmpl-" + Guid.NewGuid().ToString("N"),
                    @object = "chat.completion", created = 1, model = "fake-model",
                    choices = new[] { new { index = 0, message = new { role = "assistant", content = text.ToString() }, finish_reason = "stop" } } });
                await context.Response.OutputStream.WriteAsync(Encoding.UTF8.GetBytes(body), stop.Token);
                context.Response.Close();
                continue;
            }
            context.Response.ContentType = "text/event-stream";
            foreach (var chunk in reply)
            {
                await context.Response.OutputStream.WriteAsync(Encoding.UTF8.GetBytes(chunk), stop.Token);
                await context.Response.OutputStream.FlushAsync(stop.Token);
            }
            context.Response.Close();
        }
    }

    private static string Chunk(object delta, string? finish) => "data: " + JsonSerializer.Serialize(new { id = "chatcmpl-test", @object = "chat.completion.chunk", created = 1, model = "fake-model", choices = new[] { new { index = 0, delta, finish_reason = finish } } }) + "\n\n";

    public async ValueTask DisposeAsync()
    {
        var alreadyFailed = server.IsFaulted;
        stop.Cancel();
        listener.Close();
        try { await server; }
        catch (OperationCanceledException) when (!alreadyFailed && stop.IsCancellationRequested) { }
        catch (ObjectDisposedException) when (!alreadyFailed && stop.IsCancellationRequested) { }
        finally { stop.Dispose(); }
    }
}
