using System;
using System.Collections.Generic;
using System.Linq;
using ClientPublishAgent.Resources;
using ClientPublishAgent.Services.Harness;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace ClientPublishAgent.ViewModels;

public sealed partial class ChatEntryViewModel : ViewModelBase
{
	private readonly AgentWorkspaceViewModel _owner;
	internal ChatEntryViewModel(AgentWorkspaceViewModel owner, string role, string title, string text, HarnessApproval? approval = null)
	{
		_owner = owner;
		Role = role;
		Title = title;
		Text = text;
		Approval = approval;
		IsPendingApproval = approval is not null;
		DecisionText = approval is not null ? ChatText.Waiting : "";
	}

	public string Role { get; }
	public string Title { get; }
	public HarnessApproval? Approval { get; }
	public bool IsUser => Role == "user";
	public bool IsAssistant => Role == "assistant";
	public bool IsApproval => Approval is not null;
	public bool IsNotice => !IsUser && !IsAssistant && !IsPendingApproval;
	internal bool IsDecision => IsNotice && (IsApproval || (Role == "notice" && Title != ChatText.Notice &&
		(Text == ChatText.AllowedOnce || Text == ChatText.AllowedSession || Text == ChatText.Rejected || Text == ChatText.Expired)));
	[ObservableProperty] public partial bool IsGrouped { get; private set; }
	[ObservableProperty] public partial string DecisionSummary { get; private set; } = "";
	[ObservableProperty] public partial string DecisionDetails { get; private set; } = "";
	public string NoticeText => IsApproval ? $"{ActionTitle} · {DecisionText}"
		: Title == ChatText.Notice || string.IsNullOrEmpty(Title) ? Text : $"{ActionTitle} · {Text}";
	public string Preview => Approval?.Preview ?? "";
	public string ActionTitle => Title switch
	{
		"run_terminal" => "运行终端命令",
		"search_web" => "联网搜索",
		"read_workspace_file" or "file_access_read" => "读取文件",
		"write_workspace_file" or "file_access_write" => "写入文件",
		"file_access_list" => "列出目录",
		"file_access_search" => "搜索文件",
		"file_access_replace" => "替换文件内容",
		"file_access_delete" => "删除文件",
		"read_memory_file" => "读取记忆",
		"write_memory_file" => "写入记忆",
		"read_skill_file" or "load_skill" or "read_skill_resource" => "读取技能资源",
		"run_task_plugin" => "运行打包任务",
		"publish_latest_desktop_packages" => "发布桌面安装包和升级包",
		_ => Title
	};
	public string Impact => Title switch
	{
		"run_terminal" => "以当前用户权限运行，无沙箱。命令输出会发送给模型。",
		"search_web" => "查询会发送给上方搜索服务。",
		"run_task_plugin" or "publish_latest_desktop_packages" => "将运行本地脚本，可能修改目录、联网或上传制品。",
		"write_workspace_file" or "write_memory_file" => "将创建或覆盖文件。",
		_ when Title.StartsWith("file_access_", StringComparison.Ordinal) => "读取内容会发送给模型，修改或删除可能无法恢复。",
		_ => "请核对参数。读取的内容可能发送给模型。"
	};
	public IAsyncRelayCommand<ChatEntryViewModel> AllowOnceCommand => _owner.AllowOnceCommand;
	public IAsyncRelayCommand<ChatEntryViewModel> AllowSessionCommand => _owner.AllowSessionCommand;
	public IAsyncRelayCommand<ChatEntryViewModel> DenyToolCommand => _owner.DenyToolCommand;
	[ObservableProperty, NotifyPropertyChangedFor(nameof(ReplyBlocks))] public partial string Text { get; set; }
	[ObservableProperty, NotifyPropertyChangedFor(nameof(ReplyBlocks))] public partial bool IsStreaming { get; internal set; }
	public IEnumerable<ReplyBlock>? ReplyBlocks => IsStreaming ? null : ReplyBlock.Split(Text);
	[ObservableProperty, NotifyPropertyChangedFor(nameof(IsNotice))] public partial bool IsPendingApproval { get; set; }
	[ObservableProperty, NotifyPropertyChangedFor(nameof(NoticeText))] public partial string DecisionText { get; set; }

	internal void Resolve(string decision)
	{
		DecisionText = decision;
		IsPendingApproval = false;
	}

	// Group only adjacent, completed decisions. Each card keeps its own persisted outcome.
	internal static void GroupDecisions(IList<ChatEntryViewModel> entries)
	{
		for (var i = 0; i < entries.Count; i++)
		{
			var first = entries[i];
			if (!first.IsDecision || i + 1 == entries.Count || !entries[i + 1].IsDecision) continue;
			var group = new List<ChatEntryViewModel> { first };
			while (i + 1 < entries.Count && entries[i + 1].IsDecision)
			{
				var next = entries[++i];
				next.IsGrouped = true;
				group.Add(next);
			}
			first.DecisionSummary = string.Join(" · ", group.GroupBy(c => c.IsApproval ? c.DecisionText : c.Text)
				.Select(g => $"{g.Key} × {g.Count()}"));
			first.DecisionDetails = string.Join(Environment.NewLine, group.Select(c =>
				c.Preview.Length == 0 ? c.NoticeText : $"{c.NoticeText} · {c.Preview}"));
		}
	}

	internal StoredChatMessage Snapshot() => IsApproval
		? new("notice", Title, IsPendingApproval ? ChatText.Expired : DecisionText)
		: new(Role, Title, Text);
}
