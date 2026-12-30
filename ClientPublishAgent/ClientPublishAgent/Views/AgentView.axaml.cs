using System;
using System.Collections.Generic;
using System.Collections.Specialized;
using System.ComponentModel;
using System.Linq;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Input.Platform;
using Avalonia.Interactivity;
using Avalonia.Threading;
using ClientPublishAgent.Services.Harness;
using ClientPublishAgent.ViewModels;

namespace ClientPublishAgent.Views;

public partial class AgentView : UserControl
{
	private AgentWorkspaceViewModel? _messagesOwner;
	private readonly HashSet<ChatEntryViewModel> _observedEntries = [];
	private bool _attached;
	private bool _followTail = true;
	private bool _scrollQueued;
	private GridLength _sidebarWidth = new(252);
	private GridLength _detailsWidth = new(2, GridUnitType.Star);
	private readonly DispatcherTimer _historyTimer = new() { Interval = TimeSpan.FromMinutes(1) };

	public AgentView() : this(new AgentWorkspaceViewModel()) { }

	/// <summary>Creates the chat view with the supplied workspace and its message stream.</summary>
	public AgentView(AgentWorkspaceViewModel viewModel)
	{
		ArgumentNullException.ThrowIfNull(viewModel);
		InitializeComponent();
		SettingsView.Closed += (_, _) => ChatInput.Focus();
		ApprovalModeButton.Flyout!.Closed += (_, _) => ApprovalHelp.IsChecked = false;
		ModelSettingsButton.Flyout!.Opened += (_, _) =>
		{
			if (DataContext is AgentWorkspaceViewModel vm) ModelChoices.ItemsSource = vm.GetModelChoices();
		};
		_historyTimer.Tick += (_, _) => UpdateHistoryClock();
		ChatInput.AddHandler(InputElement.KeyDownEvent, ChatInputKeyDown, RoutingStrategies.Tunnel);
		AddHandler(InputElement.KeyDownEvent, WorkspaceKeyDown, RoutingStrategies.Tunnel);
		DataContextChanged += (_, _) => BindMessages();
		DataContext = viewModel;
	}

	protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
	{
		base.OnAttachedToVisualTree(e);
		_attached = true;
		BindMessages();
		_historyTimer.Start();
	}

	protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
	{
		_attached = false;
		_historyTimer.Stop();
		UnbindMessages();
		base.OnDetachedFromVisualTree(e);
	}

	private void BindMessages()
	{
		UnbindMessages();
		if (!_attached || DataContext is not AgentWorkspaceViewModel viewModel) return;
		_messagesOwner = viewModel;
		UpdateHistoryClock();
		UpdatePanels(viewModel);
		viewModel.ChatItems.CollectionChanged += MessagesChanged;
		viewModel.PropertyChanged += WorkspaceChanged;
		foreach (var entry in viewModel.ChatItems) Observe(entry);
		_followTail = true;
		QueueScroll();
	}

	private void UpdateHistoryClock()
	{
		if (DataContext is AgentWorkspaceViewModel viewModel) viewModel.HistoryNow = DateTimeOffset.UtcNow;
	}

	private void UnbindMessages()
	{
		if (_messagesOwner is not null)
		{
			_messagesOwner.ChatItems.CollectionChanged -= MessagesChanged;
			_messagesOwner.PropertyChanged -= WorkspaceChanged;
		}
		foreach (var entry in _observedEntries) entry.PropertyChanged -= EntryChanged;
		_observedEntries.Clear();
		_messagesOwner = null;
	}

	private void Observe(ChatEntryViewModel entry)
	{
		if (_observedEntries.Add(entry)) entry.PropertyChanged += EntryChanged;
	}

	private void MessagesChanged(object? sender, NotifyCollectionChangedEventArgs e)
	{
		if (e.Action == NotifyCollectionChangedAction.Reset)
		{
			foreach (var entry in _observedEntries) entry.PropertyChanged -= EntryChanged;
			_observedEntries.Clear();
			_followTail = true;
		}
		if (e.OldItems is not null)
			foreach (ChatEntryViewModel entry in e.OldItems)
				if (_observedEntries.Remove(entry)) entry.PropertyChanged -= EntryChanged;
		if (e.NewItems is not null)
			foreach (ChatEntryViewModel entry in e.NewItems)
			{
				Observe(entry);
				if (entry.IsUser) _followTail = true;
			}
		QueueScroll();
	}

	private void EntryChanged(object? sender, PropertyChangedEventArgs e) => QueueScroll();
	private void WorkspaceChanged(object? sender, PropertyChangedEventArgs e)
	{
		if (e.PropertyName == nameof(AgentWorkspaceViewModel.IsBusy)) QueueScroll();
		if (_messagesOwner is not { } vm) return;
		if (e.PropertyName is nameof(vm.IsDetailsVisible) or nameof(vm.IsSidebarVisible)) UpdatePanels(vm);
		if (e.PropertyName == nameof(vm.IsConnected) && vm.IsConnected)
			Dispatcher.UIThread.Post(() => ChatInput.Focus(), DispatcherPriority.Loaded);
	}

	private void UpdatePanels(AgentWorkspaceViewModel vm)
	{
		var sidebar = WorkspaceGrid.ColumnDefinitions[0];
		var details = WorkspaceGrid.ColumnDefinitions[4];
		if (sidebar.Width.Value > 0) _sidebarWidth = sidebar.Width;
		if (details.Width.Value > 0) _detailsWidth = details.Width;
		sidebar.MinWidth = vm.IsSidebarVisible ? 210 : 0;
		sidebar.MaxWidth = 390;
		sidebar.Width = vm.IsSidebarVisible ? _sidebarWidth : new GridLength(0);
		details.Width = vm.IsDetailsVisible ? _detailsWidth : new GridLength(0);
	}

	private void WorkspaceKeyDown(object? sender, KeyEventArgs e)
	{
		if (DataContext is not AgentWorkspaceViewModel vm) return;
		if (SettingsView.IsVisible)
		{
			// Let the profile dropdown handle Escape before leaving the editor.
			if (e.Key == Key.Escape && e.KeyModifiers == KeyModifiers.None &&
			    e.Source is not ComboBox { IsDropDownOpen: true })
			{
				SettingsView.GoBack();
				e.Handled = true;
			}
			return;
		}
		if (e.KeyModifiers is KeyModifiers.Control or KeyModifiers.Meta)
		{
			switch (e.Key)
			{
				case Key.OemComma:
					SettingsView.Open();
					break;
				case Key.B:
					vm.IsSidebarVisible = !vm.IsSidebarVisible;
					break;
				case Key.K:
					vm.IsSidebarVisible = true;
					HistorySearch.Focus();
					HistorySearch.SelectAll();
					break;
				case Key.N when !vm.IsBusy:
					vm.NewConversationCommand.Execute(null);
					ChatInput.Focus();
					break;
				default: return;
			}
			e.Handled = true;
		}
		else if (e.Key == Key.Escape && e.KeyModifiers == KeyModifiers.None)
		{
			if (HistorySearch.IsFocused) { vm.HistoryQuery = ""; ChatInput.Focus(); }
			else if (vm.CanCancel && (ChatInput.IsFocused || ChatScroll.IsKeyboardFocusWithin)) vm.CancelCommand.Execute(null);
			else return;
			e.Handled = true;
		}
	}

	private void FocusComposer(object? sender, RoutedEventArgs e) => ChatInput.Focus();

	private void OpenSettings(object? sender, RoutedEventArgs e)
	{
		ModelSettingsButton.Flyout?.Hide();
		SettingsView.Open();
	}

	private async void ChooseModel(object? sender, RoutedEventArgs e)
	{
		if (sender is not Button { DataContext: ModelChoice choice } || DataContext is not AgentWorkspaceViewModel vm) return;
		ModelSettingsButton.Flyout?.Hide();
		if (!choice.IsCurrent) await vm.SwitchModelAsync(choice.Connection);
		if (!SettingsView.IsVisible) ChatInput.Focus();
	}

	private void OpenToolSettings(object? sender, RoutedEventArgs e)
	{
		ApprovalModeButton.Flyout?.Hide();
		SettingsView.Open(tools: true);
	}

	private async void ChooseApprovalMode(object? sender, RoutedEventArgs e)
	{
		if (sender is not Button { Tag: ToolApprovalMode mode } || DataContext is not AgentWorkspaceViewModel vm) return;
		ApprovalModeButton.Flyout?.Hide();
		await vm.SetApprovalModeAsync(mode);
		if (!SettingsView.IsVisible) ChatInput.Focus();
	}

	private async void CopyReply(object? sender, RoutedEventArgs e)
	{
		if (sender is not Button button || TopLevel.GetTopLevel(this)?.Clipboard is not { } clipboard) return;
		var text = button.DataContext switch
		{
			ChatEntryViewModel reply => reply.Text,
			ReplyBlock block => block.Text,
			_ => null
		};
		if (text is null) return;
		try
		{
			await clipboard.SetTextAsync(text);
			ToolTip.SetTip(button, "已复制");
			ToolTip.SetIsOpen(button, true);
			DispatcherTimer.RunOnce(() =>
			{
				ToolTip.SetIsOpen(button, false);
				ToolTip.SetTip(button, button.DataContext is ReplyBlock ? null : "复制回复");
			}, TimeSpan.FromSeconds(1));
		}
		catch (Exception ex) { if (_messagesOwner is { } vm) vm.Status = "复制失败。" + ex.Message; }
	}

	private void QueueScroll()
	{
		JumpToLatest.IsVisible = !_followTail;
		if (!_attached || !_followTail || _scrollQueued) return;
		_scrollQueued = true;
		// Message measurement must finish before scrolling to its updated extent.
		Dispatcher.UIThread.Post(() =>
		{
			_scrollQueued = false;
			if (_attached && _followTail && ChatScroll.Viewport.Height > 0) ChatScroll.ScrollToEnd();
		}, DispatcherPriority.Loaded);
	}

	private void ChatScrollChanged(object? sender, ScrollChangedEventArgs e)
	{
		if (e.OffsetDelta.Y < 0 && e.ExtentDelta.Y >= 0 && e.ViewportDelta.Y == 0)
			_followTail = ChatScroll.Extent.Height - ChatScroll.Viewport.Height - ChatScroll.Offset.Y <= 32;
		if (e.ExtentDelta.Y != 0 || e.ViewportDelta.Y != 0)
		{
			QueueScroll();
			return;
		}
		if (e.OffsetDelta.Y != 0)
		{
			_followTail = ChatScroll.Extent.Height - ChatScroll.Viewport.Height - ChatScroll.Offset.Y <= 32;
			JumpToLatest.IsVisible = !_followTail;
		}
	}

	private void JumpToLatestClicked(object? sender, RoutedEventArgs e)
	{
		_followTail = true;
		QueueScroll();
	}

	private async void SessionItemClicked(object? sender, RoutedEventArgs e)
	{
		if (sender is not Control { DataContext: StoredConversation session } || DataContext is not AgentWorkspaceViewModel viewModel) return;
		await viewModel.SwitchToSessionAsync(session);
	}

	private async void RenameSessionClicked(object? sender, RoutedEventArgs e)
	{
		if (sender is not MenuItem { DataContext: StoredConversation session } || DataContext is not AgentWorkspaceViewModel viewModel) return;
		var nameInput = new TextBox { Text = session.Name, MinWidth = 280 };
		var error = new TextBlock { TextWrapping = Avalonia.Media.TextWrapping.Wrap };
		var dialog = new Window
		{
			Title = "重命名会话",
			Width = 400,
			Height = 190,
			CanResize = false,
			WindowStartupLocation = WindowStartupLocation.CenterOwner
		};
		var saveButton = new Button { Content = "保存", MinWidth = 80, IsDefault = true };
		saveButton.Click += (_, _) =>
		{
			if (viewModel.RenameSession(session, nameInput.Text ?? "")) dialog.Close();
			else error.Text = viewModel.Status;
		};
		var cancelButton = new Button { Content = "取消", MinWidth = 80, IsCancel = true };
		cancelButton.Click += (_, _) => dialog.Close();
		dialog.Content = new StackPanel
		{
			Margin = new Thickness(18),
			Spacing = 10,
			Children =
			{
				new TextBlock { Text = "会话名称" },
				nameInput,
				error,
				new StackPanel
				{
					Orientation = Avalonia.Layout.Orientation.Horizontal,
					HorizontalAlignment = Avalonia.Layout.HorizontalAlignment.Right,
					Spacing = 8,
					Children = { cancelButton, saveButton }
				}
			}
		};
		if (TopLevel.GetTopLevel(this) is not Window owner)
		{
			viewModel.Status = "无法打开重命名窗口。";
			return;
		}
		dialog.Opened += (_, _) => { nameInput.Focus(); nameInput.SelectAll(); };
		await dialog.ShowDialog(owner);
	}

	private async void DeleteSessionClicked(object? sender, RoutedEventArgs e)
	{
		if (sender is not MenuItem { DataContext: StoredConversation session } || DataContext is not AgentWorkspaceViewModel viewModel) return;
		await viewModel.DeleteSessionAsync(session);
	}

	private async void ChatInputKeyDown(object? sender, KeyEventArgs e)
	{
		if (e.KeyModifiers != KeyModifiers.None || DataContext is not AgentWorkspaceViewModel viewModel) return;
		if (e.Key == Key.Up && string.IsNullOrEmpty(ChatInput.Text) &&
			viewModel.ChatItems.LastOrDefault(c => c.IsUser) is { } previous)
		{
			viewModel.Input = previous.Text;
			ChatInput.CaretIndex = previous.Text.Length;
			e.Handled = true;
			return;
		}
		if (e.Key != Key.Enter) return;
		e.Handled = true;
		if (viewModel.CanSubmit) await viewModel.SendCommand.ExecuteAsync(null);
	}

	private async void ScriptInputKeyDown(object? sender, KeyEventArgs e)
	{
		if (e.Key != Key.Enter || e.KeyModifiers != KeyModifiers.None) return;
		e.Handled = true;
		if (DataContext is AgentWorkspaceViewModel viewModel && viewModel.IsScriptInputAvailable)
			await viewModel.SendScriptInputCommand.ExecuteAsync(null);
	}

	private void ScriptLogTextChanged(object? sender, TextChangedEventArgs e)
	{
		if (sender is TextBox log) log.CaretIndex = log.Text?.Length ?? 0;
	}
}
