using System;
using System.ComponentModel;
using System.IO;
using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.Platform.Storage;
using ClientPublishAgent.ViewModels;

namespace ClientPublishAgent.Views;

public partial class PackagingPathsView : UserControl
{
	public PackagingPathsView() => InitializeComponent();

	private async void OpenOutputDirectory(object? sender, RoutedEventArgs e)
	{
		if (sender is not Button button || DataContext is not PackagingPathsViewModel viewModel)
			return;

		var path = (button.Tag as string)?.Trim();
		if (string.IsNullOrEmpty(path) || !Path.IsPathFullyQualified(path))
		{
			viewModel.Status = "请输入输出文件夹的绝对路径。";
			return;
		}

		try
		{
			var directory = new DirectoryInfo(path);
			if (!directory.Exists)
			{
				viewModel.Status = $"输出文件夹不存在：{path}";
				return;
			}

			var topLevel = TopLevel.GetTopLevel(this);
			viewModel.Status = topLevel is not null && await topLevel.Launcher.LaunchDirectoryInfoAsync(directory)
				? $"已打开输出文件夹：{path}"
				: $"系统无法打开输出文件夹：{path}";
		}
		catch (Exception ex) when (ex is ArgumentException or IOException or UnauthorizedAccessException or Win32Exception or InvalidOperationException or NotSupportedException)
		{
			viewModel.Status = "打开文件夹失败：" + ex.Message;
		}
	}
}
