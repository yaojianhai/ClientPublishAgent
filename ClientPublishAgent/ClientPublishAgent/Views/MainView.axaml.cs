
using System;
using System.IO;
using Avalonia;
using Avalonia.Input;
using Avalonia.Input.Platform;
using Avalonia.Platform.Storage;
using Avalonia.Controls;
using Avalonia.Interactivity;
using ClientPublishAgent.ViewModels;

namespace ClientPublishAgent.Views;

public partial class MainView : UserControl
{
    public MainView()
    {
        InitializeComponent();
        LogBox.AddHandler(PointerWheelChangedEvent, (_, e) =>
        {
            if (e.Delta.Y > 0) FollowLog.IsChecked = false;
        }, RoutingStrategies.Tunnel);
        FollowLog.IsCheckedChanged += (_, _) =>
        {
            if (FollowLog.IsChecked == true) LogBox.CaretIndex = LogBox.Text?.Length ?? 0;
        };
    }

    private void ScriptLogTextChanged(object? sender, TextChangedEventArgs e)
    {
        if (FollowLog?.IsChecked == true && sender is TextBox log) log.CaretIndex = log.Text?.Length ?? 0;
    }

    private async void OpenPath(object? sender, RoutedEventArgs e)
    {
        if (DataContext is not MainViewModel vm || sender is not Button { Tag: string path } ||
            TopLevel.GetTopLevel(this) is not { } top) return;
        try
        {
            var opened = Directory.Exists(path) ? await top.Launcher.LaunchDirectoryInfoAsync(new DirectoryInfo(path))
                : path == vm.LogFile && File.Exists(path) && await top.Launcher.LaunchFileInfoAsync(new FileInfo(path));
            if (!opened) vm.Status = $"文件或目录尚未生成，或无法打开：{path}";
        }
        catch (Exception ex) { vm.Status = "打开失败：" + ex.Message; }
    }

    private async void CopyLog(object? sender, RoutedEventArgs e)
    {
        if (DataContext is not MainViewModel vm || TopLevel.GetTopLevel(this)?.Clipboard is not { } clipboard) return;
        try { await clipboard.SetTextAsync(vm.Log); }
        catch (Exception ex) { vm.Status = "复制失败：" + ex.Message; }
    }

    private async void RunTaskClicked(object? sender, RoutedEventArgs e)
    {
        if (DataContext is not MainViewModel viewModel || viewModel.IsRunning) return;
        var action = (sender as Button)?.Tag as string;
        var upload = action switch { "upload-X64" => viewModel.X64, "upload-Arm64" => viewModel.Arm64, _ => null };
        if (action == "retry") viewModel.SelectFailed();
        if (upload is null && !viewModel.HasSelection) return;
        if (upload is null && viewModel.UpgradeValidationMessage is { } error)
        {
            viewModel.Status = error;
            return;
        }
        var resume = action == "notary" || (action == "retry" && OperatingSystem.IsWindows() && !viewModel.IsBatch);
        if (viewModel.IsMacOSSelected && upload is null)
        {
            try { Services.TaskCatalog.ValidateMacSigning(viewModel.SigningIdentity, viewModel.NotaryKeychainProfile); }
            catch (InvalidOperationException ex) { viewModel.Status = ex.Message; return; }
        }
        if (action == "notary" && viewModel.IsBatch)
        {
            viewModel.Status = "继续公证需单选架构，并填写原签名身份、公证配置和目标版本。";
            return;
        }
        if (TopLevel.GetTopLevel(this) is not Window owner)
        {
            viewModel.Status = "无法打开打包确认窗口。";
            return;
        }

        var confirmed = false;
        var dialog = new Window
        {
            Title = upload is null ? "确认执行打包任务" : "确认" + upload.PendingAction,
            Width = 440,
            SizeToContent = SizeToContent.Height,
            CanResize = false,
            WindowStartupLocation = WindowStartupLocation.CenterOwner
        };
        var cancelButton = new Button { Content = "取消", MinWidth = 80 };
        cancelButton.Click += (_, _) => dialog.Close();
        var proceedButton = new Button { Content = "继续执行", MinWidth = 90 };
        proceedButton.Click += (_, _) =>
        {
            confirmed = true;
            dialog.Close();
        };
        dialog.Content = new StackPanel
        {
            Margin = new Thickness(20),
            Spacing = 12,
            Children =
            {
                new ScrollViewer
                {
                    MaxHeight = 440,
                    Content = new TextBlock
                    {
                        Text = upload is not null
                            ? upload.InstallerPending
                                ? $"{viewModel.SelectedSystem} {upload.Architecture} 升级包已上传。使用已校验的归档补做安装包，无需重新编译、公证或上传。是否继续？"
                                : $"将 {viewModel.SelectedSystem} {upload.Architecture} 升级包补传到 Artifactory 的 {viewModel.UpdateRepository(upload)}。优先复用原编号，组合任务上传成功后继续制作安装包。是否继续？"
                            : $"{viewModel.SelectedSystem} · {(viewModel.IsBeta ? "Warrenq F1 beta" : "Warrenq F1")} · {viewModel.SelectedReleaseType}\n共享依赖 · {viewModel.ArtifactEnvironmentLabel}\n" +
                            (viewModel.Upgrade is { } upgrade ? upgrade.Summary + "\n" : "") +
                            (viewModel.X64.Selected ? $"x64　{viewModel.X64.CurrentVersion} → {viewModel.X64.NextVersion}\n{viewModel.X64.OutputPath}\n" : "") +
                            (viewModel.Arm64.Selected ? $"arm64　{viewModel.Arm64.CurrentVersion} → {viewModel.Arm64.NextVersion}\n{viewModel.Arm64.OutputPath}\n" : "") +
                            (action == "notary" ? "校验原签名 DMG 及暂存目录，继续公证，不重新编译。" :
                             resume ? "校验上次编译结果，可复用时直接继续打包，否则拉取代码并重新编译。" :
                             viewModel.IsBatch ? "两个架构共用一次 git pull --ff-only 和依赖下载，随后并行打包。" : "打包前将执行 git pull --ff-only。") +
                            (viewModel.SelectedReleaseType == "安装包" ? "" : $"\n全新目录升版时生成完整包，同版本首次打包只建基线。\n升级包自动上传到 {viewModel.UpdateRepository()}，按北京时间每天从 000 递增。\n") +
                            (viewModel.SelectedReleaseType == "升级+安装包" ? "有升级包时，上传成功后再输出安装包。\n" : "") +
                            "请确认已检查本地修改并备份发布目录。脚本可能清理暂存目录，更新旧版本基线和差分产物。是否继续？",
                        TextWrapping = Avalonia.Media.TextWrapping.Wrap
                    }
                },
                new StackPanel
                {
                    Orientation = Avalonia.Layout.Orientation.Horizontal,
                    HorizontalAlignment = Avalonia.Layout.HorizontalAlignment.Right,
                    Spacing = 8,
                    Children = { cancelButton, proceedButton }
                }
            }
        };
        await dialog.ShowDialog(owner);
        if (confirmed) await viewModel.RunAfterConfirmationAsync(resume, upload);
    }
}
