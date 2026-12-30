using System;
using System.ClientModel;
using System.Collections.ObjectModel;
using System.IO;
using System.Linq;
using System.Collections.Generic;
using System.Net.Http;
using System.Text.Json;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Avalonia.Threading;
using ClientPublishAgent.Services.Harness;
using ClientPublishAgent.Services;
using ClientPublishAgent.Resources;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace ClientPublishAgent.ViewModels;

public partial class AgentWorkspaceViewModel : ViewModelBase
{
	private HarnessWorkspace? _workspace;
	private readonly PlatformStore? _store;
	private StoredConversation? _current;
	private Task? _operation;
	private bool _closing;
	private bool _restoredUnresolved;
	private bool _needsInitialTitle;
	private readonly Dictionary<(Guid Profile, Guid? Session), string> _drafts = [];
	private long _scriptInputRequestVersion;
	private readonly StringBuilder _transcript = new();
	private readonly StringBuilder _localLog = new();
	private readonly StringBuilder _assistantPreview = new();
	private IDisposable? _taskLogRefresh;
	public Func<DesktopPackagingOptions>? DesktopPackagingOptionsProvider { get; set; }
	private ChatEntryViewModel? _assistantEntry;
	public ObservableCollection<ChatEntryViewModel> ChatItems { get; } = [];
	public bool IsChatEmpty => ChatItems.Count == 0;
	public ObservableCollection<AgentProfile> Profiles { get; } = [];
	public ObservableCollection<StoredConversation> Sessions { get; } = [];
	public bool HasSessions => Sessions.Count > 0;
	[ObservableProperty, NotifyPropertyChangedFor(nameof(VisibleSessions))]
	public partial string HistoryQuery { get; set; } = "";
	public IEnumerable<StoredConversation> VisibleSessions
	{
		get
		{
			var query = HistoryQuery.Trim();
			return query.Length == 0 ? Sessions : Sessions.Where(s =>
				s.Name.Contains(query, StringComparison.OrdinalIgnoreCase) ||
				s.Transcript.Contains(query, StringComparison.OrdinalIgnoreCase)).ToArray();
		}
	}
	[ObservableProperty] public partial DateTimeOffset HistoryNow { get; set; } = DateTimeOffset.UtcNow;
	[ObservableProperty] public partial AgentProfile? SelectedProfile { get; set; }
	[ObservableProperty] public partial StoredConversation? SelectedSession { get; set; }
	[ObservableProperty, NotifyPropertyChangedFor(nameof(ActiveProfile)), NotifyPropertyChangedFor(nameof(ModelConnectionHint))]
	public partial string ProfileName { get; set; } = "Personal Assistant";
	[ObservableProperty, NotifyPropertyChangedFor(nameof(CustomInstructions))] public partial string Instructions { get; set; } = "";
	// Keep the stored default intact: existing conversations are bound to its exact text.
	public string CustomInstructions
	{
		get => Instructions == AgentProfile.DefaultInstructions ? "" : Instructions;
		set
		{
			if (!string.IsNullOrEmpty(value)) Instructions = value;
			else Instructions = SelectedProfile?.Instructions == "" ? "" : AgentProfile.DefaultInstructions;
		}
	}
	[ObservableProperty] public partial string WorkspaceRoot { get; set; } = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
	[ObservableProperty] public partial bool EnableFiles { get; set; }
	[ObservableProperty] public partial bool EnableTerminal { get; set; }
	[ObservableProperty] public partial bool EnablePackaging { get; set; }
	[ObservableProperty] public partial bool EnableMemory { get; set; }
	[ObservableProperty] public partial bool EnableSkills { get; set; }
	[ObservableProperty] public partial bool EnableAutoMemory { get; set; }
	[ObservableProperty] public partial bool EnableAutoSkills { get; set; }
	[ObservableProperty] public partial bool EnableWebSearch { get; set; }
	[ObservableProperty] public partial string SearchEndpoint { get; set; } = "";
	[ObservableProperty] public partial string MemoryDirectory { get; set; } = ".agent-memory";
	[ObservableProperty] public partial string SkillsDirectory { get; set; } = ".agent-skills";
	[ObservableProperty] public partial string MarketServerRoot { get; set; } = "";
	[ObservableProperty] public partial bool EnableBackground { get; set; }
	[ObservableProperty] public partial bool EnableTelemetry { get; set; }
	[ObservableProperty] public partial bool EnableCompaction { get; set; }
	[ObservableProperty] public partial int ContextTokens { get; set; } = 32000;
	[ObservableProperty] public partial int OutputTokens { get; set; } = 4096;
	[ObservableProperty] public partial string HistoryWarning { get; set; } = "";
	[ObservableProperty] public partial string SessionName { get; set; } = "New conversation";
	[ObservableProperty] public partial string HarnessInfo { get; set; } = "";
	[ObservableProperty] public partial string ModeText { get; set; } = "未初始化";
	[ObservableProperty] public partial string TodoText { get; set; } = "暂无待办";
	[ObservableProperty] public partial bool IsDetailsVisible { get; set; }
	[ObservableProperty] public partial bool IsSidebarVisible { get; set; } = true;
	[ObservableProperty] public partial string ThreadTitle { get; private set; } = "新会话";
	public string ActiveProfile => !_needsInitialTitle && _current?.ProfileSnapshot is { } profile ? profile.Name : ProfileName;
	public bool HasMultipleProfiles => Profiles.Count > 1;
	public string ModelConnectionHint => HasMultipleProfiles ? $"模型连接 · {ActiveProfile}" : "模型连接";
	public string ActiveModel => !_needsInitialTitle && _current?.ProfileSnapshot is { } profile ? profile.Model :
		string.IsNullOrWhiteSpace(Model) ? "选择模型" : Model;
	public string CacheInfo => _store is null ? "" : $"对话与日志保存在本机，请保护此目录中的敏感内容。\n{_store.Root}";
	public string CapabilityCatalog => "工作区：真实 Harness FileAccessProvider + 隔离 FileSystemAgentFileStore（读/写/列表/搜索/替换/删除需授权），另有带内容 hash 的简化读写工具。默认逐次审批，也可在聊天中允许当前会话的所有已启用工具。\n" + string.Join("\n", TaskCatalog.Plugins.Select(p => p.Id + " · " + p.Description)) +
		"\n终端命令具有完整权限；批准后输出（包括错误和可能回显的输入）最多 8192 字符发送给当前模型，凭据脱敏不能保证完全识别。会话自动批准同样适用；本轮终端命令重复或连续两次产生相同的完整非空输出/失败结果时，暂停后续终端自动执行并要求审批；每轮自动批准最多执行 8 次工具调用。\n手动 memory / skills 需授权。独立自动 memory：每轮重新读取指定目录 UTF-8 md/txt/json 文本并送到配置模型，跨会话持久，不写聊天。独立自动 skills：真实 AgentSkillsProvider + 受限 SDK source，每轮刷新 SKILL.md 元数据广告；load_skill/read_skill_resource 需授权并受 hash 锁定，无脚本 runner、不可执行。\n自动目录预算：8 层、256 entries、128 files、64KiB/文件、256KiB 总量；symlink/junction 拒绝，损坏/超限显式失败。请手工创建目录。内容不可信，已识别凭据脱敏。\n联网搜索：用户配置 SearXNG JSON /search endpoint（服务须启用 JSON）；适用于 DeepSeek/OpenAI-compatible。授权后 query 发给该服务，不附带模型密钥，不跟随 redirect、不访问结果 URL。只返回前10条标题/URL/片段/来源，外部内容不可信。\nOTel：仅 opt-in 本地 instrumentation，无默认 exporter。\n背景 Researcher：仅推理，无文件/终端/联网工具。\nTodo / plan / execute：真实 Harness providers；模式直接切换并持久保存。";

	public AgentWorkspaceViewModel() : this(null) { }
	public AgentWorkspaceViewModel(PlatformStore? store)
	{
		Profiles.CollectionChanged += (_, _) =>
		{
			OnPropertyChanged(nameof(HasMultipleProfiles));
			OnPropertyChanged(nameof(ModelConnectionHint));
		};
		ChatItems.CollectionChanged += (_, _) =>
		{
			OnPropertyChanged(nameof(IsChatEmpty));
			OnPropertyChanged(nameof(CanStartNewConversation));
		};
		try
		{
			_store = store ?? new PlatformStore();
			foreach (var profile in _store.LoadProfiles()) Profiles.Add(profile);
			SelectedProfile = Profiles.FirstOrDefault(p => p.Id == _store.LastSelectedProfileId) ?? Profiles[0];
		}
		catch (Exception ex) { _store = null; Status = "本地缓存加载失败（不会覆盖损坏数据）：" + ex.Message; }
	}

	partial void OnSelectedProfileChanged(AgentProfile? value)
	{
		if (value is null) return;
		ApplyProfile(value);
		RefreshHistory();
	}

	internal void ApplyProfile(AgentProfile value)
	{
		SetModel(ModelConnection.From(value));
		LoadModels(value);
		ScriptsDirectory = value.ScriptsDirectory; ProfileName = value.Name; Instructions = value.Instructions;
		MarketServerRoot = value.MarketServerRoot;
		WorkspaceRoot = value.WorkspaceRoot; EnableFiles = value.Files; EnableTerminal = value.Terminal;
		EnablePackaging = value.Packaging; EnableBackground = value.BackgroundResearch; EnableTelemetry = value.Telemetry;
		EnableMemory = value.FileMemory; EnableSkills = value.Skills; MemoryDirectory = value.MemoryDirectory; SkillsDirectory = value.SkillsDirectory;
		EnableAutoMemory = value.AutoMemory; EnableAutoSkills = value.AutoSkills;
		EnableWebSearch = value.WebSearch; SearchEndpoint = value.SearchEndpoint ?? "";
		EnableCompaction = value.Compaction; ContextTokens = value.ContextTokens; OutputTokens = value.OutputTokens;
	}
	partial void OnSelectedSessionChanged(StoredConversation? value) { if (value is not null) SessionName = value.Name; }
	// Clearing a TextBox can send null before the next keystroke.
	private static string TrimSetting(string? value) => value?.Trim() ?? "";
	internal AgentProfile CaptureProfile() => new()
	{
		Id = SelectedProfile?.Id ?? Guid.NewGuid(), Name = TrimSetting(ProfileName), Instructions = Instructions ?? "",
		Endpoint = TrimSetting(Endpoint), Model = TrimSetting(Model), KeyEnvironmentVariable = TrimSetting(KeyEnvironmentVariable),
		ScriptsDirectory = TrimSetting(ScriptsDirectory), WorkspaceRoot = TrimSetting(WorkspaceRoot), Files = EnableFiles,
		MarketServerRoot = TrimSetting(MarketServerRoot),
		FileMemory = EnableMemory, Skills = EnableSkills, MemoryDirectory = TrimSetting(MemoryDirectory), SkillsDirectory = TrimSetting(SkillsDirectory),
		AutoMemory = EnableAutoMemory, AutoSkills = EnableAutoSkills, WebSearch = EnableWebSearch,
		SearchEndpoint = string.IsNullOrWhiteSpace(SearchEndpoint) ? null : SearchEndpoint.Trim(),
		Terminal = EnableTerminal, Packaging = EnablePackaging, BackgroundResearch = EnableBackground,
		Telemetry = EnableTelemetry, Compaction = EnableCompaction, ContextTokens = ContextTokens, OutputTokens = OutputTokens
	};
	[RelayCommand]
	private void SaveProfile() => TrySaveProfile();
	internal bool TrySaveProfile()
	{
		if (!RequireStore() || !CanEditSettings) return false;
		try
		{
			var profile = CaptureProfile();
			if (string.IsNullOrWhiteSpace(profile.Name)) throw new ArgumentException("Agent 名称不能为空。");
			if (IsAddingModel) EditedModel.Validate();
			var next = Profiles.Where(p => p.Id != profile.Id).Append(profile).ToList();
			_store!.SaveProfiles(next, profile.Id, OtherModels);
			Profiles.Clear(); foreach (var p in next) Profiles.Add(p);
			SelectedProfile = profile;
			LoadModels(profile);
			if (_needsInitialTitle && _current?.Binding != profile.Binding) RevokeSessionApproval();
			Status = IsConnected && !_needsInitialTitle ? "已保存，新会话将使用最新设置。" : "配置已保存。";
			return true;
		}
		catch (Exception ex) { Status = "保存配置失败：" + ex.Message; return false; }
	}
	[RelayCommand]
	private void NewProfile()
	{
		if (!RequireStore() || !CanEditSettings) return;
		try
		{
			var profile = new AgentProfile { Name = "New Agent" };
			_store!.SaveProfiles(Profiles.Append(profile), profile.Id);
			Profiles.Add(profile); SelectedProfile = profile;
			Status = "新 Agent 已保存。";
		}
		catch (Exception ex) { Status = "新增配置失败：" + ex.Message; }
	}
	[RelayCommand]
	private void DeleteProfile()
	{
		if (!RequireStore() || !CanEditSettings || SelectedProfile is null) return;
		try
		{
			var history = _store!.Search("", SelectedProfile.Id);
			if (_store.SearchIssues.Count > 0)
				throw new InvalidOperationException("存在损坏或不兼容历史，无法确认归属，禁止删除 Agent。请先修复历史缓存：" +
					string.Join("；", _store.SearchIssues.Select(i => i.FileName + "：" + i.Message)));
			if (history.Count > 0) throw new InvalidOperationException("请先逐个删除此 Agent 的历史会话。");
			if (Profiles.Count < 2) throw new InvalidOperationException("至少保留一个 Agent。");
			var next = Profiles.Where(p => p.Id != SelectedProfile.Id).ToArray();
			_store.SaveProfiles(next, next[0].Id);
			Profiles.Clear(); foreach (var p in next) Profiles.Add(p); SelectedProfile = Profiles[0];
			Status = "Agent 已删除。";
		}
		catch (Exception ex) { Status = "删除失败：" + ex.Message; }
	}
	private void RefreshHistory()
	{
		if (!RequireStore()) return;
		try
		{
			var selectedId = SelectedSession?.Id ?? _current?.Id;
			var history = _store!.Search("", SelectedProfile?.Id);
			Sessions.Clear(); foreach (var s in history) Sessions.Add(s);
			OnPropertyChanged(nameof(HasSessions));
			OnPropertyChanged(nameof(VisibleSessions));
			SelectedSession = selectedId is { } id ? Sessions.FirstOrDefault(s => s.Id == id) : null;
			HistoryWarning = _store.SearchIssues.Count == 0 ? "" : "警告：部分历史缓存无法加载，已隔离；无法确认归属，禁止删除 Agent。\n" +
				string.Join("\n", _store.SearchIssues.Select(i => i.FileName + "：" + i.Message));
			if (HistoryWarning.Length > 0) Status = HistoryWarning;
		}
		catch (Exception ex) { HistoryWarning = Status = "历史缓存读取失败：" + ex.Message; }
	}
	private bool RequireStore()
	{
		if (_store is not null) return true;
		Status = "本地缓存不可用：无法保存、新增、删除或恢复会话；不会覆盖损坏数据。请修复缓存后重启。";
		return false;
	}
	[RelayCommand] private void RefreshSessions() => RefreshHistory();
	[RelayCommand]
	private void RenameSession()
	{
		if (!RequireStore() || SelectedSession is not { } session) return;
		RenameSession(session, SessionName);
	}
	public bool RenameSession(StoredConversation session, string name)
	{
		if (!RequireStore() || IsBusy) return false;
		try
		{
			_store!.Rename(session.Id, name);
			if (_current?.Id == session.Id)
			{
				_current = _current with { Name = name.Trim() };
				ThreadTitle = name.Trim();
			}
			Status = "";
			RefreshHistory();
			return true;
		}
		catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidOperationException or ArgumentException or JsonException)
		{
			Status = "重命名失败：" + ex.Message;
			return false;
		}
	}
	[RelayCommand]
	private async Task DeleteSessionAsync()
	{
		if (RequireStore() && SelectedSession is { } session) await DeleteSessionAsync(session);
	}
	public async Task<bool> DeleteSessionAsync(StoredConversation session)
	{
		if (!RequireStore() || IsBusy) return false;
		var wasCurrent = IsConnected && _current?.Id == session.Id;
		try
		{
			if (wasCurrent)
			{
				await DisconnectAsync();
				if (IsConnected) return false;
			}
			_store!.Delete(session.Id);
			_drafts.Remove((session.ProfileId, session.Id));
			if (SelectedSession?.Id == session.Id) SelectedSession = null;
			RefreshHistory();
			if (wasCurrent)
			{
				await StartNewConversationAsync();
			}
			else Status = "历史已永久删除。";
			return true;
		}
		catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidOperationException or ArgumentException)
		{
			Status = "删除失败：" + ex.Message;
			return false;
		}
	}
	public async Task SwitchToSessionAsync(StoredConversation session)
	{
		if (!RequireStore() || IsBusy) return;
		if (_current?.Id == session.Id && IsConnected)
		{
			SelectedSession = session;
			return;
		}
		if (ResolveSessionProfile(session) is null)
		{
			SelectedSession = Sessions.FirstOrDefault(s => s.Id == _current?.Id);
			Status = "此会话绑定了其他配置。请在「设置」中切回原配置，或新建会话。";
			return;
		}
		SelectedSession = session;
		if (IsConnected)
		{
			await DisconnectCoreAsync(updateHistoryOrder: false);
			if (IsConnected) return;
		}
		await OpenAsync(true);
	}

	public ObservableCollection<HarnessApproval> Approvals { get; } = [];

	[ObservableProperty, NotifyPropertyChangedFor(nameof(NeedsSetup)), NotifyPropertyChangedFor(nameof(CanAddModel))] public partial string Endpoint { get; set; } = "";
	[ObservableProperty, NotifyPropertyChangedFor(nameof(NeedsSetup)), NotifyPropertyChangedFor(nameof(CanAddModel)), NotifyPropertyChangedFor(nameof(ActiveModel))] public partial string Model { get; set; } = "";
	[ObservableProperty, NotifyPropertyChangedFor(nameof(NeedsSetup)), NotifyPropertyChangedFor(nameof(CanAddModel))] public partial string KeyEnvironmentVariable { get; set; } = "";
	[ObservableProperty] public partial string ScriptsDirectory { get; set; } = "";
	[ObservableProperty, NotifyPropertyChangedFor(nameof(CanSubmit))] public partial string Input { get; set; } = "";
	[ObservableProperty] public partial string Conversation { get; set; } = "";
	[ObservableProperty] public partial string TaskLog { get; set; } = "";
	[ObservableProperty] public partial string ScriptInput { get; set; } = "";
	[ObservableProperty] public partial bool IsScriptInputAvailable { get; set; }
	[ObservableProperty] public partial bool IsScriptInteractionExpanded { get; set; }
	[ObservableProperty] public partial string Status { get; set; } = "";
	[ObservableProperty] public partial string ActivityText { get; private set; } = "";
	public bool NeedsSetup => !IsConnected && _store is not null &&
		(string.IsNullOrWhiteSpace(Endpoint) || string.IsNullOrWhiteSpace(Model) || string.IsNullOrWhiteSpace(KeyEnvironmentVariable));
	public bool CanSubmit => CanSend && !string.IsNullOrWhiteSpace(Input);
	public bool ShowSend => !IsBusy && !HasApproval;

	[ObservableProperty]
	[NotifyPropertyChangedFor(nameof(CanConnect))]
	[NotifyPropertyChangedFor(nameof(CanEditSettings))]
	[NotifyPropertyChangedFor(nameof(CanSend))]
	[NotifyPropertyChangedFor(nameof(CanSubmit))]
	[NotifyPropertyChangedFor(nameof(CanType))]
	[NotifyPropertyChangedFor(nameof(CanStartNewConversation))]
	[NotifyPropertyChangedFor(nameof(CanDecide))]
	[NotifyPropertyChangedFor(nameof(CanCancel))]
	[NotifyPropertyChangedFor(nameof(CanDisconnect))]
	[NotifyPropertyChangedFor(nameof(CanRevokeSessionApproval))]
	[NotifyPropertyChangedFor(nameof(ShowSend))]
	[NotifyCanExecuteChangedFor(nameof(AllowOnceCommand))]
	[NotifyCanExecuteChangedFor(nameof(AllowSessionCommand))]
	[NotifyCanExecuteChangedFor(nameof(DenyToolCommand))]
	public partial bool IsBusy { get; set; }

	[ObservableProperty]
	[NotifyPropertyChangedFor(nameof(CanConnect))]
	[NotifyPropertyChangedFor(nameof(CanEditSettings))]
	[NotifyPropertyChangedFor(nameof(CanSend))]
	[NotifyPropertyChangedFor(nameof(CanSubmit))]
	[NotifyPropertyChangedFor(nameof(NeedsSetup))]
	[NotifyPropertyChangedFor(nameof(ActiveModel))]
	[NotifyPropertyChangedFor(nameof(ActiveProfile))]
	[NotifyPropertyChangedFor(nameof(ModelConnectionHint))]
	[NotifyPropertyChangedFor(nameof(CanType))]
	[NotifyPropertyChangedFor(nameof(CanStartNewConversation))]
	[NotifyPropertyChangedFor(nameof(CanCancel))]
	[NotifyPropertyChangedFor(nameof(CanDisconnect))]
	public partial bool IsConnected { get; set; }

	[ObservableProperty]
	[NotifyPropertyChangedFor(nameof(CanSend))]
	[NotifyPropertyChangedFor(nameof(CanSubmit))]
	[NotifyPropertyChangedFor(nameof(CanDecide))]
	[NotifyPropertyChangedFor(nameof(CanCancel))]
	[NotifyPropertyChangedFor(nameof(ShowSend))]
	public partial bool HasApproval { get; set; }

	[ObservableProperty]
	[NotifyPropertyChangedFor(nameof(ApprovalDetails))]
	[NotifyPropertyChangedFor(nameof(CanDecide))]
	public partial HarnessApproval? SelectedApproval { get; set; }

	[ObservableProperty]
	[NotifyPropertyChangedFor(nameof(CanRevokeSessionApproval))]
	[NotifyPropertyChangedFor(nameof(ApprovalModeText))]
	[NotifyPropertyChangedFor(nameof(AsksForApproval))]
	[NotifyPropertyChangedFor(nameof(AssistedApprovalEnabled))]
	[NotifyPropertyChangedFor(nameof(SessionApprovalEnabled))]
	public partial ToolApprovalMode ApprovalMode { get; private set; }
	public bool AsksForApproval => ApprovalMode == ToolApprovalMode.Ask;
	public bool AssistedApprovalEnabled => ApprovalMode == ToolApprovalMode.Assisted;
	public bool SessionApprovalEnabled => ApprovalMode == ToolApprovalMode.Full;
	public string ApprovalModeText => ApprovalMode switch
	{
		ToolApprovalMode.Full => ChatText.SessionApproval,
		ToolApprovalMode.Assisted => ChatText.AssistedApproval,
		_ => ChatText.DefaultApproval
	};

	public bool CanConnect => _store is not null && !IsBusy && !IsConnected && !_closing;
	public bool CanEditSettings => _store is not null && !IsBusy && !_closing;
	public bool CanSend => !IsBusy && !HasApproval && !_closing &&
		(IsConnected ? _workspace?.State is HarnessState.Ready or HarnessState.Cancelled : CanConnect);
	public bool CanType => !_closing && (IsConnected || CanConnect);
	public bool CanStartNewConversation => IsConnected && !IsBusy && !_closing && ChatItems.Any(c => c.Role == "user");
	public bool CanDecide => !IsBusy && !_closing && SelectedApproval is not null;
	public bool CanCancel => (IsConnected && IsBusy) || HasApproval || (_workspace?.HasBackgroundWork == true);
	public bool CanDisconnect => IsConnected && !IsBusy && !_closing;
	public bool CanRevokeSessionApproval => !AsksForApproval && !IsBusy && !_closing;
	public string ApprovalDetails => SelectedApproval is { } item
		? $"工具：{item.Task}\n目录：{item.PublishRootDirectory}" +
		  (string.IsNullOrEmpty(item.CurrentVersion) ? "" : $"\n当前版本：{item.CurrentVersion}\n目标版本：{item.NextVersion}\n地址：{item.OssHost}") + $"\n\n{item.Details}"
		: "没有待审批的工具请求。";

	[RelayCommand]
	private async Task NewConversationAsync()
	{
		if (!IsBusy) HistoryQuery = "";
		if (_needsInitialTitle) RevokeSessionApproval();
		if (!CanStartNewConversation || _workspace is null) return;
		await DisconnectAsync();
		if (!IsConnected) await StartNewConversationAsync();
	}
	private async Task StartNewConversationAsync()
	{
		if (!CanConnect) return;
		SelectedSession = null;
		SessionName = "New conversation";
		await OpenAsync(false);
	}
	public async Task InitializeOnStartupAsync()
	{
		if (IsConnected || IsBusy || _closing || NeedsSetup || _store is null) return;
		await StartNewConversationAsync();
	}
	[RelayCommand]
	private async Task RestoreSessionAsync()
		=> await OpenAsync(true);
	private async Task OpenAsync(bool restore)
	{
		if (!RequireStore() || !CanConnect) return;
		if (restore && SelectedSession is null) { Status = "请选择历史会话。"; return; }
		if (NeedsSetup) { Status = "请先配置 API 地址、模型和密钥环境变量名。"; return; }
		var selectedHistory = SelectedSession;
		if (!TrySaveProfile()) return;
		IsBusy = true;
		Status = "";
		try
		{
			var stored = restore ? _store!.Load(selectedHistory!.Id) : null;
			var profile = stored is null ? CaptureProfile() : ResolveSessionProfile(stored)
				?? throw new InvalidOperationException("此会话绑定的模型连接或其他设置已更改。请先恢复原配置。");
			if (stored is not null) PlatformStore.ValidateBinding(stored, profile);
			var settings = new HarnessSettings(profile.Endpoint, profile.Model, profile.KeyEnvironmentVariable, profile.ScriptsDirectory, profile);
			_workspace = new HarnessWorkspace(settings, line => Dispatcher.UIThread.Invoke(() => AppendTaskLog(line)),
				desktopPackagingOptionsProvider: DesktopPackagingOptionsProvider);
			_workspace.ScriptInputAvailabilityChanged += ScriptInputAvailabilityChanged;
			_workspace.ScriptInputRequested += ScriptInputRequested;
			if (stored is not null) await _workspace.RestoreAsync(stored, profile);
			else await _workspace.InitializeAsync();
			_current = stored ?? new StoredConversation { ProfileId = profile.Id, Binding = profile.Binding, ProfileSnapshot = profile, Name = SessionName };
			_needsInitialTitle = stored is null;
			ThreadTitle = stored?.Name ?? "新会话";
			if (stored is not null && !string.IsNullOrEmpty(Input))
			{
				_drafts[(profile.Id, null)] = Input;
				Input = "";
			}
			if (string.IsNullOrEmpty(Input) && _drafts.Remove((profile.Id, stored?.Id), out var draft)) Input = draft;
			_restoredUnresolved = stored?.UnsafeToResume == true;
			_transcript.Clear().Append(stored?.Transcript ?? "");
			_localLog.Clear().Append(stored?.Log ?? "");
			Conversation = TrimLog(stored?.Transcript ?? ""); TaskLog = TrimLog(stored?.Log ?? "");
			ChatItems.Clear();
			_assistantEntry = null;
			ApprovalMode = ToolApprovalMode.Ask;
			if (stored?.Messages is { } messages)
				foreach (var message in messages) ChatItems.Add(new ChatEntryViewModel(this, message.Role, message.Title, message.Text));
			else if (!string.IsNullOrEmpty(stored?.Transcript))
				ChatItems.Add(new ChatEntryViewModel(this, "notice", ChatText.History, stored.Transcript));
			ChatEntryViewModel.GroupDecisions(ChatItems);
			IsConnected = true;
			if (stored is not null) await SaveCurrentAsync(updateHistoryOrder: false);
			else
			{
				UpdateWorkspaceDetails(await _workspace.SerializeAsync());
			}
			Status = stored?.UnsafeToResume == true ? "旧审批已失效，未完成的任务不会自动执行。" : HistoryWarning;
		}
		catch (Exception ex)
		{
			_workspace?.Dispose();
			_workspace = null;
			IsConnected = false;
			Status = $"打开会话失败：{ex.Message}";
		}
		finally { IsBusy = false; OnPropertyChanged(nameof(CanSend)); }
	}

	[RelayCommand]
	private async Task SendScriptInputAsync()
	{
		if (!IsScriptInputAvailable || _workspace is null) return;
		var input = ScriptInput;
		var requestVersion = _scriptInputRequestVersion;
		ScriptInput = "";
		try
		{
			await _workspace.SendScriptInputAsync(input);
			if (requestVersion == _scriptInputRequestVersion) IsScriptInteractionExpanded = false;
		}
		catch (Exception ex) when (ex is IOException or InvalidOperationException or ArgumentException)
		{
			if (IsScriptInputAvailable) ScriptInput = input;
			Status = string.Format(ChatText.ScriptInputError, ex.Message);
		}
	}

	private void ScriptInputAvailabilityChanged(bool available) => Dispatcher.UIThread.Invoke(() =>
	{
		IsScriptInputAvailable = available;
		if (available && IsBusy) ActivityText = "正在执行…";
		if (!available) { ScriptInput = ""; IsScriptInteractionExpanded = false; }
	});
	private void ScriptInputRequested() => Dispatcher.UIThread.Invoke(() =>
	{
		_scriptInputRequestVersion++;
		FlushTaskLog();
		if (IsScriptInputAvailable) IsScriptInteractionExpanded = true;
	});

	private async Task<bool> EnsureConversationAsync()
	{
		if (IsConnected && _needsInitialTitle && _current is { } current && current.Binding != CaptureProfile().Binding)
		{
			if (!TrySaveProfile()) return false;
			await DisconnectCoreAsync(updateHistoryOrder: false, keepInput: true);
			if (IsConnected) return false;
		}
		if (!IsConnected) await StartNewConversationAsync();
		return IsConnected;
	}

	[RelayCommand]
	private async Task SendAsync()
	{
		if (!CanSend) return;
		var message = Input?.Trim() ?? "";
		if (message.Length == 0) return;
		HistoryQuery = "";
		if (!await EnsureConversationAsync()) return;
		var workspace = _workspace;
		if (workspace is null) return;
		var previousTranscript = _transcript.ToString();
		Input = "";
		var userMessage = new ChatEntryViewModel(this, "user", ChatText.You, workspace.RedactLocal(message));
		ChatItems.Add(userMessage);
		_assistantEntry = null;
		_assistantPreview.Clear();
		AppendTranscript($"\n\n你：{message}");
		if (_needsInitialTitle && _current is not null)
		{
			var title = workspace.RedactLocal(message).ReplaceLineEndings(" ").Trim();
			_current = _current with { Name = title };
			SessionName = title;
			IsBusy = true;
			var sessionSaved = false;
			try
			{
				await SaveCurrentAsync();
				_needsInitialTitle = false;
				ThreadTitle = title;
				OnPropertyChanged(nameof(CanEditSettings));
				sessionSaved = true;
			}
			catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidOperationException or ArgumentException or JsonException)
			{
				ChatItems.Remove(userMessage);
				_transcript.Clear().Append(previousTranscript);
				Conversation = TrimLog(previousTranscript);
				Input = message;
				Status = "无法创建历史会话，消息未发送：" + ex.Message;
			}
			finally
			{
				if (_needsInitialTitle)
				{
					IsBusy = false;
					OnPropertyChanged(nameof(CanSend));
				}
			}
			if (!sessionSaved) return;
		}
		await RunAsync(() => workspace.SendAsync(message, StreamText, discardPreview: DiscardPreview));
	}
	[RelayCommand]
	private Task ApproveAsync() => DecideAsync(true);

	[RelayCommand(CanExecute = nameof(CanDecideCard))]
	private Task AllowOnceAsync(ChatEntryViewModel entry) => DecideCardAsync(entry, true, false);
	[RelayCommand(CanExecute = nameof(CanDecideCard))]
	private Task AllowSessionAsync(ChatEntryViewModel entry) => DecideCardAsync(entry, true, true);
	[RelayCommand(CanExecute = nameof(CanDecideCard))]
	private Task DenyToolAsync(ChatEntryViewModel entry) => DecideCardAsync(entry, false, false);
	private bool CanDecideCard(ChatEntryViewModel? entry) => !IsBusy && !_closing && entry?.IsPendingApproval == true &&
		Approvals.Any(a => a.Id == entry.Approval?.Id);

	private async Task DecideCardAsync(ChatEntryViewModel entry, bool approved, bool session)
	{
		if (!CanDecideCard(entry) || _workspace is null || entry.Approval is not { } approval) return;
		var deciding = ChatItems.Where(c => c.IsPendingApproval && (session || c.Approval?.Id == approval.Id)).ToArray();
		foreach (var card in deciding)
		{
			card.Resolve(session ? ChatText.AllowedSession : approved ? ChatText.AllowedOnce : ChatText.Rejected);
			var pending = Approvals.Single(a => a.Id == card.Approval!.Id);
			Approvals.Remove(pending);
		}
		SelectedApproval = Approvals.FirstOrDefault();
		HasApproval = Approvals.Count > 0;
		ChatEntryViewModel.GroupDecisions(ChatItems);
		_assistantEntry = null;
		_assistantPreview.Clear();
		AppendTranscript($"\n\n[{entry.DecisionText}：{approval.Task}]");
		await RunAsync(() => session
			? _workspace.ApproveSessionAsync(approval.Id, StreamText, discardPreview: DiscardPreview)
			: _workspace.DecideAsync(approval.Id, approved, StreamText, discardPreview: DiscardPreview),
			executingApproval: approved && !HasApproval);
	}

	[RelayCommand]
	private async Task ApproveSessionAsync()
	{
		if (!CanDecide || _workspace is null || SelectedApproval is null) return;
		var entry = ChatItems.FirstOrDefault(c => c.Approval?.Id == SelectedApproval.Id);
		if (entry is not null) await DecideCardAsync(entry, true, true);
	}

	internal async Task SetApprovalModeAsync(ToolApprovalMode mode)
	{
		if (!CanEditSettings || mode == ApprovalMode) return;
		if (mode == ToolApprovalMode.Ask) { RevokeSessionApproval(); return; }
		if (!await EnsureConversationAsync() || _workspace is null || !CanEditSettings) return;
		try
		{
			_workspace.SetApprovalMode(mode);
			ApprovalMode = _workspace.ApprovalMode;
		}
		catch (InvalidOperationException ex) { Status = ex.Message; }
	}

	[RelayCommand]
	private void RevokeSessionApproval()
	{
		if (!CanRevokeSessionApproval || _workspace is null) return;
		_workspace.RevokeSessionApproval();
		ApprovalMode = ToolApprovalMode.Ask;
	}

	[RelayCommand]
	private Task RejectAsync() => DecideAsync(false);

	private async Task DecideAsync(bool approved)
	{
		if (!CanDecide || _workspace is null || SelectedApproval is null) return;
		var entry = ChatItems.FirstOrDefault(c => c.Approval?.Id == SelectedApproval.Id);
		if (entry is not null) await DecideCardAsync(entry, approved, false);
	}

	private async Task RunAsync(Func<Task<HarnessResult>> action, bool executingApproval = false)
	{
		IsBusy = true;
		Status = "";
		ActivityText = executingApproval ? "正在执行…" : HasApproval ? "" : ChatText.Thinking;
		try
		{
			var running = action();
			ApprovalMode = _workspace?.ApprovalMode ?? ToolApprovalMode.Ask;
			_operation = running;
			var result = await running;
			CommitReply(result.Text);
			if (result.Notice is { } notice)
				AppendConversation(notice);
			_restoredUnresolved = false;
			Approvals.Clear();
			foreach (var approval in result.Approvals)
			{
				Approvals.Add(approval);
				if (!ChatItems.Any(c => c.Approval?.Id == approval.Id))
					ChatItems.Add(new ChatEntryViewModel(this, "approval", approval.Task,
						_workspace!.RedactLocal(FormatApprovalDetails(approval)), approval));
			}
			SelectedApproval = Approvals.Count > 0 ? Approvals[0] : null;
			HasApproval = Approvals.Count > 0;
		}
		catch (OperationCanceledException)
		{
			DiscardPreview();
			_restoredUnresolved = true;
			ExpireApprovalCards();
			Approvals.Clear(); SelectedApproval = null; HasApproval = false;
			AppendConversation("已停止。已执行的操作可在任务日志中查看。");
		}
		catch (Exception ex)
		{
			DiscardPreview();
			ExpireApprovalCards();
			Approvals.Clear(); SelectedApproval = null; HasApproval = false;
			AppendConversation($"任务失败。{ex.Message}\n请新建会话后重试。");
		}
		finally
		{
			ActivityText = "";
			ApprovalMode = _workspace?.ApprovalMode ?? ToolApprovalMode.Ask;
			await Dispatcher.UIThread.InvokeAsync(() => { });
			try { await SaveCurrentAsync(); }
			catch (Exception ex) { Status = "本地历史保存失败：" + ex.Message + "；请勿关闭应用，重试断开以保存。"; }
			_operation = null;
			IsBusy = false; OnPropertyChanged(nameof(CanSend));
		}
	}

	[RelayCommand]
	private void Cancel()
	{
		if (_workspace is null) return;
		_workspace.Cancel();
		_restoredUnresolved = true;
		ExpireApprovalCards();
		ApprovalMode = ToolApprovalMode.Ask;
		if (!IsBusy)
		{
			Approvals.Clear(); SelectedApproval = null; HasApproval = false;
			Status = "";
			OnPropertyChanged(nameof(CanSend));
		}
	}

	[RelayCommand]
	private async Task DisconnectAsync() => await DisconnectCoreAsync(updateHistoryOrder: true);

	private async Task DisconnectCoreAsync(bool updateHistoryOrder, bool keepInput = false)
	{
		if (!CanDisconnect || _workspace is null) return;
		IsBusy = true;
		try
		{
			if (_workspace.HasBackgroundWork) _restoredUnresolved = true;
			await _workspace.StopBackgroundAsync(); await SaveCurrentAsync(updateHistoryOrder);
		}
		catch (Exception ex) { Status = "保存失败，未断开：" + ex.Message; return; }
		finally { IsBusy = false; }
		_workspace.Dispose();
		ExpireApprovalCards();
		// Drafts belong only to the current session and never enter the transcript or cache.
		if (!keepInput && _current is { } current && !string.IsNullOrEmpty(Input))
		{
			_drafts[(current.ProfileId, _needsInitialTitle ? null : current.Id)] = Input;
			Input = "";
		}
		ChatItems.Clear();
		ThreadTitle = "新会话";
		_workspace = null;
		ApprovalMode = ToolApprovalMode.Ask;
		_current = null;
		Approvals.Clear(); SelectedApproval = null; HasApproval = false;
		IsConnected = false;
		Status = "已断开；历史已保留，可选择恢复或新建。";
	}

	private async Task SaveCurrentAsync(bool updateHistoryOrder = true)
	{
		if (_workspace is null || _current is null) return;
		if (_needsInitialTitle && !ChatItems.Any(c => c.Role == "user")) return;
		if (!RequireStore()) throw new InvalidOperationException(Status);
		var state = await _workspace.SerializeAsync();
		if (_taskLogRefresh is not null) FlushTaskLog();
		var unsafeState = _workspace.State != HarnessState.Ready || _restoredUnresolved || _workspace.HasBackgroundWork;
		var transcript = _workspace.RedactLocal(_transcript.ToString());
		var log = _workspace.RedactLocal(_localLog.ToString());
		_transcript.Clear().Append(transcript); _localLog.Clear().Append(log);
		Conversation = TrimLog(transcript); TaskLog = TrimLog(log);
		_current = _current with { Session = state, Transcript = transcript, Log = log,
			Messages = ChatItems.Select(c => c.Snapshot()).Select(m => m with { Title = _workspace.RedactLocal(m.Title), Text = _workspace.RedactLocal(m.Text) }).ToArray(),
			UnsafeToResume = unsafeState, Updated = updateHistoryOrder ? DateTimeOffset.UtcNow : _current.Updated };
		_store!.Save(_current, updateHistoryOrder);
		UpdateWorkspaceDetails(state);
		RefreshHistory();
	}
	private void UpdateWorkspaceDetails(JsonElement state)
	{
		HarnessInfo = state.ToString();
		if (state.TryGetProperty("stateBag", out var bag))
		{
			var currentMode = bag.TryGetProperty("AgentModeProvider", out var mode) && mode.TryGetProperty("currentMode", out var value)
				? value.GetString() : null;
			ModeText = currentMode switch
			{
				"plan" => "规划",
				"execute" => "自动执行",
				_ => currentMode ?? "未初始化"
			};
			TodoText = bag.TryGetProperty("TodoProvider", out var todo) && todo.TryGetProperty("items", out var items) && items.GetArrayLength() > 0
				? string.Join(Environment.NewLine, items.EnumerateArray().Select(item =>
					(item.TryGetProperty("isComplete", out var done) && done.GetBoolean() ? "✓ " : "□ ") +
					(item.TryGetProperty("title", out var title) ? title.GetString() : item.GetRawText())))
				: "暂无待办";
		}
	}
	public async Task<bool> CloseAsync()
	{
		_closing = true;
		_workspace?.Cancel();
		ExpireApprovalCards();
		while (IsBusy) await Task.Delay(30);
		try
		{
			if (_workspace is not null) await _workspace.StopBackgroundAsync();
			await SaveCurrentAsync();
			_workspace?.Dispose(); _workspace = null;
			return true;
		}
		catch (Exception ex) { Status = "关闭时保存失败，窗口保留：" + ex.Message; _closing = false; return false; }
	}

	private void StreamText(string text) => Dispatcher.UIThread.Invoke(() =>
	{
		ActivityText = "";
		_assistantPreview.Append(text);
		ShowAssistantText(_assistantPreview.ToString(), streaming: true);
	});
	private void ShowAssistantText(string text, bool streaming = false)
	{
		if (_assistantEntry is null)
		{
			_assistantEntry = new ChatEntryViewModel(this, "assistant", ChatText.Agent, _workspace?.RedactLocal(text) ?? text)
				{ IsStreaming = streaming };
			ChatItems.Add(_assistantEntry);
		}
		else
		{
			_assistantEntry.Text = _workspace?.RedactLocal(text) ?? text;
			_assistantEntry.IsStreaming = streaming;
		}
	}
	private void CommitReply(string text)
	{
		if (string.IsNullOrWhiteSpace(text)) DiscardPreview();
		else
		{
			ShowAssistantText(text);
			AppendTranscript("\n\nAgent：" + text);
			_assistantPreview.Clear();
			_assistantEntry = null;
		}
	}
	private void DiscardPreview() => Dispatcher.UIThread.Invoke(() =>
	{
		if (_assistantEntry is not null) ChatItems.Remove(_assistantEntry);
		_assistantEntry = null;
		_assistantPreview.Clear();
	});
	private static string FormatApprovalDetails(HarnessApproval approval)
	{
		var lines = new List<string>();
		if (!string.IsNullOrWhiteSpace(approval.PublishRootDirectory)) lines.Add($"目录：{approval.PublishRootDirectory}");
		if (!string.IsNullOrWhiteSpace(approval.CurrentVersion)) lines.Add($"版本：{approval.CurrentVersion} → {approval.NextVersion}");
		if (!string.IsNullOrWhiteSpace(approval.OssHost)) lines.Add($"地址：{approval.OssHost}");
		if (!string.IsNullOrWhiteSpace(approval.Details)) lines.Add(approval.Details);
		return string.Join(Environment.NewLine, lines);
	}
	private void AppendConversation(string text)
	{
		_assistantEntry = null;
		ChatItems.Add(new ChatEntryViewModel(this, "notice", ChatText.Notice, _workspace?.RedactLocal(text.Trim()) ?? text.Trim()));
		AppendTranscript("\n\n" + text.Trim());
	}
	private void ExpireApprovalCards()
	{
		foreach (var entry in ChatItems.Where(c => c.IsPendingApproval)) entry.Resolve(ChatText.Expired);
		ChatEntryViewModel.GroupDecisions(ChatItems);
	}
	private void AppendTranscript(string text)
	{
		text = _workspace?.RedactLocal(text) ?? text;
		_transcript.Append(text); Conversation = TrimLog(Conversation + text);
	}
	private void AppendTaskLog(string line)
	{
		_localLog.Append(line).AppendLine();
		_taskLogRefresh ??= DispatcherTimer.RunOnce(FlushTaskLog, TimeSpan.FromMilliseconds(80), DispatcherPriority.Background);
	}
	private void FlushTaskLog()
	{
		_taskLogRefresh?.Dispose();
		_taskLogRefresh = null;
		var redacted = _workspace?.RedactLocal(_localLog.ToString()) ?? _localLog.ToString();
		_localLog.Clear().Append(redacted);
		TaskLog = TrimLog(redacted);
	}
	private static string TrimLog(string text) => text.Length <= 200_000 ? text : text[^200_000..];
	private static bool IsExpected(Exception ex) => ex is IOException or UnauthorizedAccessException or
		InvalidOperationException or ArgumentException or NotSupportedException or HttpRequestException or
		ClientResultException or JsonException or System.ComponentModel.Win32Exception;
}
