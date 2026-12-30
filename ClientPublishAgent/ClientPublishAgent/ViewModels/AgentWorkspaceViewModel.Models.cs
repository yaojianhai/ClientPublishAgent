using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using ClientPublishAgent.Services.Harness;
using CommunityToolkit.Mvvm.ComponentModel;

namespace ClientPublishAgent.ViewModels;

public sealed record ModelChoice(ModelConnection Connection, bool IsCurrent);

public partial class AgentWorkspaceViewModel
{
    [ObservableProperty, NotifyPropertyChangedFor(nameof(HasOtherModels))]
    public partial IReadOnlyList<ModelConnection> OtherModels { get; private set; } = [];
    [ObservableProperty] public partial bool IsAddingModel { get; private set; }
    public bool CanAddModel => EditedModel.IsComplete;
    public bool HasOtherModels => OtherModels.Count > 0;
    internal bool ModelsChanged => IsAddingModel || (SelectedProfile is { } selected && _store is not null &&
        !OtherModels.SequenceEqual(_store.OtherModelsFor(selected.Id)));
    internal ModelConnection EditedModel => new(TrimSetting(Endpoint), TrimSetting(Model), TrimSetting(KeyEnvironmentVariable));

    private void LoadModels(AgentProfile profile)
    {
        OtherModels = _store?.OtherModelsFor(profile.Id) ?? [];
        IsAddingModel = false;
    }

    private void SetModel(ModelConnection connection)
    {
        Endpoint = connection.Endpoint;
        Model = connection.Model;
        KeyEnvironmentVariable = connection.KeyEnvironmentVariable;
    }

    // The form edits the primary connection. All moves stay in memory until Save.
    internal void EditModel(ModelConnection? next)
    {
        var current = EditedModel;
        var others = OtherModels.ToList();
        if (next is not null && !others.Remove(next)) throw new InvalidOperationException("模型连接已更改，请重新选择。");
        if (current != new ModelConnection("", "", "") || next is null)
        {
            current.Validate();
            if (OtherModels.Any(m => m.ForComparison() == current.ForComparison())) throw new ArgumentException("该模型连接已存在。");
            others.Insert(0, current);
        }
        OtherModels = others;
        SetModel(next ?? new ModelConnection("", "", ""));
        IsAddingModel = next is null;
    }

    internal void CancelModelAdd()
    {
        if (!IsAddingModel || !HasOtherModels) return;
        SetModel(OtherModels[0]);
        OtherModels = OtherModels.Skip(1).ToArray();
        IsAddingModel = false;
    }

    internal void RemoveOtherModel(ModelConnection model) =>
        OtherModels = OtherModels.Where(m => m != model).ToArray();

    internal IReadOnlyList<ModelChoice> GetModelChoices()
    {
        var current = !_needsInitialTitle && _current?.ProfileSnapshot is { } snapshot
            ? ModelConnection.From(snapshot) : EditedModel;
        return OtherModels.Prepend(EditedModel).Where(m => m.IsComplete).Distinct()
            .Select(m => new ModelChoice(m, m == current)).ToArray();
    }

    // Never use an endpoint from a history file. Only a saved connection with an identical
    // profile binding may resume the conversation, and this does not change the default.
    private AgentProfile? ResolveSessionProfile(StoredConversation session)
    {
        if (SelectedProfile?.Id != session.ProfileId) return null;
        var primary = CaptureProfile();
        if (primary.Binding == session.Binding) return primary;
        return OtherModels.Select(m => m.ApplyTo(primary)).FirstOrDefault(p => p.Binding == session.Binding);
    }

    public async Task SwitchModelAsync(ModelConnection model)
    {
        if (!CanEditSettings || SelectedProfile is null) return;
        if (HasApproval) { Status = "请先处理或取消待审批的操作。"; return; }
        if (GetModelChoices().FirstOrDefault(c => c.Connection == model) is not { IsCurrent: false }) return;
        try
        {
            model.Validate();
            if (string.IsNullOrWhiteSpace(PlatformStore.ReadKey(model.KeyEnvironmentVariable)))
                throw new InvalidOperationException($"未找到环境变量 {model.KeyEnvironmentVariable}，请先设置密钥。");
            if (EditedModel != model)
            {
                var before = CaptureProfile();
                EditModel(model);
                if (!TrySaveProfile()) { ApplyProfile(before); return; }
            }
        }
        catch (Exception ex) when (ex is InvalidOperationException or ArgumentException)
        {
            Status = ex.Message;
            return;
        }

        if (IsConnected)
        {
            await DisconnectCoreAsync(updateHistoryOrder: false, keepInput: _needsInitialTitle);
            if (IsConnected) return;
        }
        await StartNewConversationAsync();
    }
}
