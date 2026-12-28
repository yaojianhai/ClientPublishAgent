using System;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace ClientPublishAgent.Services;

public static class PackagingVersionReader
{
	internal static readonly (string CurrentVersion, string NextVersion) InitialVersions = ("1.0.0", "1.0.0");

	private static readonly Regex PatchFileNamePattern = new(
		@"^(?:(?<patch>patch)|app)_v(?<from>(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*))_to_v(?<to>(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*))\.(?(patch)zip|dmg)$",
		RegexOptions.CultureInvariant | RegexOptions.IgnoreCase);

	public static (string CurrentVersion, string NextVersion) GetVersionsOrDefault(string outputRoot, out bool hasHistory, bool beta = false)
	{
		var versions = GetLatestPatchVersions(outputRoot) ?? (beta ? GetBetaVersions(outputRoot) : null);
		hasHistory = versions.HasValue;
		return versions ?? ("1.0.0", "1.0.1");
	}

	internal static (string CurrentVersion, string NextVersion) GetManualVersions(string root, string runtime, bool beta)
	{
		if (GetLatestPatchVersions(root) is { } versions) return versions;

		// 首次发布可能只有安装包。复用产物路径规则，避免跨渠道或架构读取。
		var template = DesktopReleasePlan.InstallerRelativePath(runtime, "*", beta);
		var directory = Path.Combine(root, Path.GetDirectoryName(template)!);
		if (!Directory.Exists(directory)) return InitialVersions;

		var pattern = Path.GetFileName(template);
		var start = pattern.IndexOf('*');
		var suffixLength = pattern.Length - start - 1;
		Version? latest = null;
		foreach (var file in new DirectoryInfo(directory).EnumerateFiles(pattern))
		{
			if (file.Length == 0 || file.Name.Length <= start + suffixLength) continue;
			var text = file.Name[start..^suffixLength];
			if (Version.TryParse(text, out var version) && version.Build >= 0 && version.Revision < 0 &&
				version.ToString() == text && version > latest)
				latest = version;
		}
		return latest is null ? InitialVersions : (latest.ToString(), IncrementVersion(latest.ToString()));
	}

	public static string? ReadBaseline(string root)
	{
		var manifest = Path.Combine(root, "OldRelease", "generalupdate.manifest.json");
		if (!File.Exists(manifest)) return null;
		using var document = JsonDocument.Parse(File.ReadAllText(manifest));
		if (!document.RootElement.TryGetProperty("clientVersion", out var value) || value.ValueKind != JsonValueKind.String)
			throw new InvalidDataException("升级基线中缺少版本号：" + manifest);
		return value.GetString();
	}

	public static (string CurrentVersion, string NextVersion)? GetBetaVersions(string root)
	{
		if (!Directory.Exists(root)) return null;
		var latest = Directory.EnumerateDirectories(root, "back_*")
			.Select(path => Path.GetFileName(path)[5..])
			.Where(value => Regex.IsMatch(value, @"^\d+\.\d+\.\d+$") && Version.TryParse(value, out _))
			.Select(Version.Parse).Max();
		return latest is null ? null : (latest.ToString(), IncrementVersion(latest.ToString()));
	}

	public static (string CurrentVersion, string NextVersion)? GetLatestPatchVersions(string outputRoot)
	{
		ArgumentException.ThrowIfNullOrWhiteSpace(outputRoot);
		var mac = new DirectoryInfo(outputRoot).Name is "osx-arm64" or "osx-x64";
		var patchDirectory = Path.Combine(outputRoot, "OutputPatchPackage");
		var latestPatch = (Directory.Exists(patchDirectory) ? Directory.EnumerateFiles(patchDirectory) : [])
			.Select(path => new FileInfo(path))
			.Select(file => (File: file, Match: PatchFileNamePattern.Match(file.Name)))
			.Where(item => item.Match.Success && (!mac || !item.Match.Groups["patch"].Success))
			.OrderByDescending(item => item.File.LastWriteTimeUtc)
			.ThenByDescending(item => item.File.Name, StringComparer.OrdinalIgnoreCase)
			.FirstOrDefault();
		if (mac && latestPatch.File is null) return null;
		var currentVersion = latestPatch.File is null ? ReadBaseline(outputRoot) : latestPatch.Match.Groups["to"].Value;
		if (currentVersion is null) return null;
		return (currentVersion, IncrementVersion(currentVersion));
	}

	public static string IncrementVersion(string currentVersion)
	{
		var parts = currentVersion.Split('.');
		if (parts.Length != 3 || !int.TryParse(parts[0], NumberStyles.None, CultureInfo.InvariantCulture, out var major) ||
			!int.TryParse(parts[1], NumberStyles.None, CultureInfo.InvariantCulture, out var minor) ||
			!int.TryParse(parts[2], NumberStyles.None, CultureInfo.InvariantCulture, out var patch) ||
			minor > 99 || patch > 99)
		{
			throw new InvalidDataException($"增量包文件名中的版本号无效或超出 0-99 进位范围：{currentVersion}");
		}

		patch++;
		if (patch == 100)
		{
			patch = 0;
			minor++;
			if (minor == 100)
			{
				minor = 0;
				try { major = checked(major + 1); }
				catch (OverflowException ex) { throw new InvalidDataException("版本号主版本已达到上限。", ex); }
			}
		}

		return string.Create(CultureInfo.InvariantCulture, $"{major}.{minor}.{patch}");
	}
}
