using System;
using System.Text.RegularExpressions;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Documents;
using Avalonia.Media;

namespace ClientPublishAgent.Views;

// Format common inline Markdown as selectable text. Never interpret HTML or load external resources.
public sealed partial class ReplyTextBlock : SelectableTextBlock
{
	public static readonly StyledProperty<string> SourceProperty =
		AvaloniaProperty.Register<ReplyTextBlock, string>(nameof(Source), "");

	public string Source
	{
		get => GetValue(SourceProperty);
		set => SetValue(SourceProperty, value);
	}

	[GeneratedRegex(@"`[^`\r\n]+`|\*\*[^*\r\n]+\*\*")]
	private static partial Regex InlineMarkup();

	protected override void OnPropertyChanged(AvaloniaPropertyChangedEventArgs change)
	{
		base.OnPropertyChanged(change);
		if (change.Property != SourceProperty) return;
		var content = new InlineCollection();
		var first = true;
		foreach (var line in (Source ?? "").ReplaceLineEndings("\n").Split('\n'))
		{
			if (!first) content.Add(new LineBreak());
			first = false;
			var level = line.IndexOf(' ');
			var heading = level is >= 1 and <= 6 && line.AsSpan(0, level).IndexOfAnyExcept('#') < 0;
			var body = heading ? line[(level + 1)..] : line.StartsWith("- ", StringComparison.Ordinal) ? "• " + line[2..] : line;
			var index = 0;
			foreach (Match span in InlineMarkup().Matches(body))
			{
				if (span.Index > index) Add(body[index..span.Index]);
				if (span.Value[0] == '`') Add(span.Value[1..^1], code: true);
				else Add(span.Value[2..^2], bold: true);
				index = span.Index + span.Length;
			}
			if (index < body.Length) Add(body[index..]);

			void Add(string text, bool bold = false, bool code = false)
			{
				var run = new Run(text);
				if (heading || bold) run.FontWeight = FontWeight.SemiBold;
				if (heading) run.FontSize = level <= 2 ? 18 : 16;
				if (code) run.FontFamily = new FontFamily("Cascadia Code,Consolas,monospace");
				content.Add(run);
			}
		}
		Inlines = content;
	}
}
