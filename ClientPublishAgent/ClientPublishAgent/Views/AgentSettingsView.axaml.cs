using System;
using System.ComponentModel;
using System.Linq;
using System.Threading;
using System.ClientModel;
using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.Threading;
using ClientPublishAgent.Services.Harness;
using ClientPublishAgent.ViewModels;

namespace ClientPublishAgent.Views;

public partial class AgentSettingsView : UserControl
{
    private AgentProfile? _original;
    private string _previousStatus = "";
    private bool _syncingProvider;
    private CancellationTokenSource? _probe;
    internal event EventHandler? Closed;

    public AgentSettingsView() => InitializeComponent();

    internal void Open(bool tools = false)
    {
        if (DataContext is not AgentWorkspaceViewModel { CanEditSettings: true } vm || IsVisible) return;
        RememberProfile(vm);
        SyncProvider(vm);
        Feedback.Text = "";
        DiscardButton.IsVisible = false;
        WorkspaceSection.IsExpanded = false;
        ProfileManagement.IsExpanded = false;
        Sections.SelectedItem = tools ? ToolsSection : ConnectionSection;
        SettingsScroll.ScrollToHome();
        IsVisible = true;
        vm.PropertyChanged += EditingChanged;
        Dispatcher.UIThread.Post(() =>
        {
            if (!IsVisible) return;
            if (tools) ToolsSection.Focus();
            else if (string.IsNullOrEmpty(vm.Endpoint)) ProviderPicker.Focus();
            else ModelInput.Focus();
        }, DispatcherPriority.Loaded);
    }

    private void RememberProfile(AgentWorkspaceViewModel vm)
    {
        _original = vm.CaptureProfile();
        _previousStatus = vm.Status;
        ProfileActions.IsEnabled = true;
    }

    private void EditingChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (sender is not AgentWorkspaceViewModel vm || vm.SelectedProfile is null ||
            e.PropertyName is nameof(vm.Status) or nameof(vm.HistoryNow)) return;
        // Switching profiles reloads every field. Don't let it overwrite an unfinished edit.
        if (e.PropertyName == nameof(vm.Endpoint)) SyncProvider(vm);
        if (e.PropertyName is nameof(vm.Endpoint) or nameof(vm.Model) or nameof(vm.KeyEnvironmentVariable))
            CancelProbe();
        ProfileActions.IsEnabled = !vm.ModelsChanged && vm.CaptureProfile() == vm.SelectedProfile && !InvalidTokenText();
        Feedback.Text = "";
        DiscardButton.IsVisible = false;
    }

    private bool InvalidTokenText() => !int.TryParse(ContextLimit.Text, out _) || !int.TryParse(OutputLimit.Text, out _);

    private void Back(object? sender, RoutedEventArgs e) => GoBack();

    internal void GoBack()
    {
        if (DataContext is not AgentWorkspaceViewModel vm) return;
        if (vm.ModelsChanged || vm.CaptureProfile() != _original || InvalidTokenText())
        {
            Feedback.Text = "有未保存的更改。";
            DiscardButton.IsVisible = true;
            return;
        }
        RestoreAndClose(vm);
    }

    private void Discard(object? sender, RoutedEventArgs e)
    {
        if (DataContext is AgentWorkspaceViewModel vm) RestoreAndClose(vm);
    }

    private void RestoreAndClose(AgentWorkspaceViewModel vm)
    {
        if (_original is null) return;
        vm.SelectedProfile = vm.Profiles.First(p => p.Id == _original.Id);
        vm.ApplyProfile(_original);
        vm.Status = _previousStatus;
        CloseEditor(vm);
    }

    private void Save(object? sender, RoutedEventArgs e)
    {
        if (DataContext is not AgentWorkspaceViewModel { CanEditSettings: true } vm) return;
        if (vm.EnableWebSearch || !string.IsNullOrWhiteSpace(vm.SearchEndpoint))
        {
            try { SearxSearch.ValidateEndpoint(vm.SearchEndpoint?.Trim() ?? ""); }
            catch (ArgumentException)
            {
                Sections.SelectedItem = ToolsSection;
                Feedback.Text = vm.EnableWebSearch
                    ? "请填写有效的 SearXNG 搜索地址，不能包含凭据、查询参数或片段。"
                    : "搜索地址无效。请打开联网搜索，修改或清空地址后再关闭。";
                if (vm.EnableWebSearch) SearchInput.Focus();
                return;
            }
        }
        if (vm.EnableCompaction && (InvalidTokenText() || vm.ContextTokens < 2048 ||
            vm.OutputTokens < 256 || vm.OutputTokens >= vm.ContextTokens / 2))
        {
            Sections.SelectedItem = AdvancedSection;
            CompactionSection.IsExpanded = true;
            Feedback.Text = "上下文至少为 2048，输出至少为 256 且小于上下文的一半。请填写整数。";
            CompactionSection.BringIntoView();
            return;
        }
        if (!vm.TrySaveProfile())
        {
            Feedback.Text = vm.Status;
            return;
        }
        CloseEditor(vm);
    }

    private void CloseEditor(AgentWorkspaceViewModel vm)
    {
        CancelProbe();
        vm.PropertyChanged -= EditingChanged;
        // A failed text-to-integer conversion leaves the control out of sync with its source.
        if (InvalidTokenText())
        {
            ContextLimit.SetCurrentValue(TextBox.TextProperty, vm.ContextTokens.ToString());
            OutputLimit.SetCurrentValue(TextBox.TextProperty, vm.OutputTokens.ToString());
        }
        _original = null;
        IsVisible = false;
        Closed?.Invoke(this, EventArgs.Empty);
    }

    private void SyncProvider(AgentWorkspaceViewModel vm)
    {
        _syncingProvider = true;
        try
        {
            var endpoint = vm.EditedModel.Endpoint.TrimEnd('/');
            ProviderPicker.SelectedItem = endpoint.Length == 0 ? null
                : ModelPreset.All.FirstOrDefault(p => p.Endpoint == endpoint) ?? ModelPreset.All.Last();
        }
        finally { _syncingProvider = false; }
    }

    private void ProviderSelected(object? sender, SelectionChangedEventArgs e)
    {
        if (_syncingProvider || sender is not ComboBox { SelectedItem: ModelPreset preset } ||
            DataContext is not AgentWorkspaceViewModel vm) return;
        // Never carry a service's key name to a different provider automatically.
        vm.Endpoint = preset.Endpoint;
        vm.Model = preset.Model;
        vm.KeyEnvironmentVariable = preset.KeyEnvironmentVariable;
    }

    private void AddModel(object? sender, RoutedEventArgs e) => EditConnection(null);
    private void SelectModel(object? sender, RoutedEventArgs e)
    {
        if (sender is Button { DataContext: ModelConnection model }) EditConnection(model);
    }

    private void EditConnection(ModelConnection? model)
    {
        if (DataContext is not AgentWorkspaceViewModel vm) return;
        try
        {
            vm.EditModel(model);
            SettingsScroll.ScrollToHome();
            if (model is null) ProviderPicker.Focus();
            else ModelInput.Focus();
        }
        catch (Exception ex) when (ex is InvalidOperationException or ArgumentException) { Feedback.Text = ex.Message; }
    }

    private void CancelAddModel(object? sender, RoutedEventArgs e)
    {
        if (DataContext is AgentWorkspaceViewModel vm) vm.CancelModelAdd();
    }

    private void RemoveModel(object? sender, RoutedEventArgs e)
    {
        if (sender is Button { DataContext: ModelConnection model } && DataContext is AgentWorkspaceViewModel vm)
        {
            vm.RemoveOtherModel(model);
            Feedback.Text = "保存后移除该连接，已有会话不会删除。";
        }
    }

    private void CancelProbe()
    {
        _probe?.Cancel();
        _probe = null;
        TestModelButton.IsEnabled = true;
    }

    private async void TestConnection(object? sender, RoutedEventArgs e)
    {
        if (DataContext is not AgentWorkspaceViewModel vm || _probe is not null) return;
        using var probe = new CancellationTokenSource(TimeSpan.FromSeconds(25));
        _probe = probe;
        TestModelButton.IsEnabled = false;
        Feedback.Text = "正在测试连接…";
        string result;
        try { result = await vm.EditedModel.TestAsync(probe.Token); }
        catch (OperationCanceledException) { result = "连接超时，请检查网络和 API 地址。"; }
        catch (ClientResultException ex)
        {
            result = ex.Status switch
            {
                401 or 403 => "认证失败，请检查密钥和模型访问权限。",
                400 or 404 => "请检查基础地址、模型名称和聊天接口兼容性。",
                429 => "请求受限，请检查服务商的额度或稍后重试。",
                _ => $"连接失败（HTTP {ex.Status}）。请检查服务状态。"
            };
        }
        catch (ArgumentException ex) { result = ex.Message; }
        catch (InvalidOperationException ex) { result = ex.Message; }
        catch (Exception) { result = "测试失败，请检查网络和服务商的流式聊天接口。"; }
        if (_probe != probe) return;
        _probe = null;
        TestModelButton.IsEnabled = true;
        Feedback.Text = result;
    }

    private void ResetInstructions(object? sender, RoutedEventArgs e)
    {
        if (DataContext is AgentWorkspaceViewModel { CanEditSettings: true } vm)
        {
            vm.CustomInstructions = "";
            InstructionsInput.Focus();
        }
    }

    private void NewProfile(object? sender, RoutedEventArgs e) => ManageProfile(create: true);

    private void DeleteProfile(object? sender, RoutedEventArgs e)
    {
        DeleteButton.Flyout?.Hide();
        ManageProfile(create: false);
    }

    private void ManageProfile(bool create)
    {
        if (DataContext is not AgentWorkspaceViewModel vm || !ProfileActions.IsEnabled) return;
        var previousId = vm.SelectedProfile?.Id;
        if (create) vm.NewProfileCommand.Execute(null);
        else vm.DeleteProfileCommand.Execute(null);
        // Creation and deletion are persisted by the existing commands immediately.
        if (previousId != vm.SelectedProfile?.Id) RememberProfile(vm);
        Feedback.Text = vm.Status;
    }

    private void SectionChanged(object? sender, SelectionChangedEventArgs e) => SettingsScroll?.ScrollToHome();

    private void ShowTools(object? sender, RoutedEventArgs e) => Sections.SelectedItem = ToolsSection;

    private void ShowWorkspace(object? sender, RoutedEventArgs e)
    {
        Sections.SelectedItem = ConnectionSection;
        WorkspaceSection.IsExpanded = true;
        Dispatcher.UIThread.Post(() => WorkspaceInput.Focus(), DispatcherPriority.Loaded);
    }

    private void OpenPackagingPaths(object? sender, RoutedEventArgs e) =>
        (TopLevel.GetTopLevel(this) as MainWindow)?.ShowPackagingPaths();

    private void OpenManualTasks(object? sender, RoutedEventArgs e) =>
        (TopLevel.GetTopLevel(this) as MainWindow)?.ShowManualTasks();
}
