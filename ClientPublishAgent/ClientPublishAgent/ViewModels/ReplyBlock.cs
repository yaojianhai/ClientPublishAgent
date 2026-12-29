using System;
using System.Collections.Generic;

namespace ClientPublishAgent.ViewModels;

public sealed record ReplyBlock(string Text, string? Language = null)
{
	public bool IsCode => Language is not null;

	// Only complete fenced blocks get a separate copy action. Keep incomplete replies intact.
	public static IEnumerable<ReplyBlock> Split(string text)
	{
		var start = 0;
		var fence = -1;
		var body = 0;
		var language = "";
		for (var pos = 0; pos < text.Length;)
		{
			var end = text.IndexOf('\n', pos);
			if (end < 0) end = text.Length;
			if (end - pos >= 3 && text.AsSpan(pos, 3).SequenceEqual("```"))
			{
				var marker = text[(pos + 3)..end].Trim();
				if (fence < 0 && !marker.Contains('`'))
				{
					fence = pos;
					language = marker;
					body = end + 1;
				}
				else if (fence >= 0 && marker.Length == 0)
				{
					if (fence > start && text[start..fence].TrimEnd('\r', '\n') is { Length: > 0 } prose)
						yield return new(prose);
					yield return new(text[body..pos], language);
					start = end + 1;
					fence = -1;
				}
			}
			pos = end + 1;
		}
		if (start < text.Length) yield return new(text[start..]);
	}
}
