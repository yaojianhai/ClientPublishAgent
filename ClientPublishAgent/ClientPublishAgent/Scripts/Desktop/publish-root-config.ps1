function Sync-DesktopSource {
	param([Parameter(Mandatory)][string]$SourceDirectory)
	if (-not (Test-Path -LiteralPath $SourceDirectory -PathType Container)) {
		throw "源码目录不存在，无法拉取最新代码：$SourceDirectory"
	}
	if (-not (Get-Command git -CommandType Application -ErrorAction SilentlyContinue)) {
		throw "未找到 Git，请先安装 Git 并配置 PATH。"
	}
	Write-Host '[阶段] 拉取源码'
	Write-Host "打包前拉取源码（仅允许快进）：$SourceDirectory"
	& git -C $SourceDirectory pull --ff-only
	if ($LASTEXITCODE -ne 0) { throw "Git 拉取失败（退出代码：$LASTEXITCODE），已停止发布。请检查网络、认证、上游分支及本地修改。" }
	$commit = & git -C $SourceDirectory rev-parse --short HEAD
	if ($LASTEXITCODE -ne 0) { throw '无法读取源码提交号。' }
	Write-Host "源码拉取完成，提交 $commit"
}

function Assert-MacDistributionSettings([string]$Identity, [string]$Profile) {
	if ([string]::IsNullOrWhiteSpace($Identity) -or $Identity.Trim() -eq '-' -or [string]::IsNullOrWhiteSpace($Profile)) {
		throw 'macOS 打包必须提供 Developer ID Application 签名身份和 notarytool 钥匙串配置名称。'
	}
}

function Assert-DesktopUploadReady($Root, $Runtime) {
	if ([IO.File]::Exists((Join-Path $Root "OutputPatchPackage/.$Runtime.installer.json"))) {
		throw "上次升级包已上传，安装包待完成。请先补做安装包：publish-upgrade-archive.ps1 -Retry -RuntimeIdentifier $Runtime -RootDirectory '$Root'"
	}
	$pending = Join-Path $Root "OutputPatchPackage/.$Runtime.upload.json"
	if ([IO.File]::Exists($pending)) {
		throw "上次升级包尚未上传。请先补传，避免更新基线：publish-upgrade-archive.ps1 -Retry -RuntimeIdentifier $Runtime -RootDirectory '$Root'"
	}
}

# 组合任务先提交升级基线和备份，上传成功后才允许生成安装包。
function Publish-DesktopArchive($Root, $Runtime, $Current, $Next, $DeferredUpload, $Installer = $null, [switch]$Beta) {
	$request = @{ RootDirectory=$Root; RuntimeIdentifier=$Runtime; CurrentVersion=$Current; NextVersion=$Next }
	if ($Beta) { $request.Beta = $true }
	if ($null -ne $Installer) { $request.Installer = $Installer }
	if ($null -ne $DeferredUpload) { $DeferredUpload.Value = $request }
	else { & (Join-Path $PSScriptRoot 'publish-upgrade-archive.ps1') @request }
}

function Get-BetaPublishRoot([string]$Root, [string]$Runtime) {
	$base = [IO.DirectoryInfo]::new($Root)
	if ($base.Name -eq $Runtime) { $base = $base.Parent }
	if (!$base) { throw '无法确定测试版的输出目录。' }
	# 与 TaskCatalog.GetBetaRoot 一致。桌面端传入实际输出路径，独立运行时也支持正式版配置路径。
	$project = if ($base.Parent) { Join-Path $base.Parent.FullName $base.Name } else { Join-Path $base.FullName 'WarrenqF1' }
	if (!$project.EndsWith('-Beta', [StringComparison]::OrdinalIgnoreCase)) { $project += '-Beta' }
	return Join-Path $project $Runtime
}

function Assert-BetaPublishRoot([string]$Root, [string]$Runtime) {
	$directory = [IO.DirectoryInfo]::new($Root)
	if ($directory.Name -ne $Runtime -or !$directory.Parent -or
		!$directory.Parent.Name.EndsWith('-Beta', [StringComparison]::OrdinalIgnoreCase)) {
		throw "测试版必须使用独立的 <项目名>-Beta/$Runtime 发布目录，请在组合入口传入 -Beta。"
	}
}

# 旧正式版本清单没有渠道字段。beta 必须显式标记，不能靠改目录名切换基线。
function Assert-DesktopRecordChannel($Record, [string]$Path, [switch]$Beta) {
	$channel = $Record.PSObject.Properties['Channel']
	if (!$Beta -and !$channel) { return }
	$expected = if ($Beta) { 'beta' } else { 'stable' }
	if ($channel.Value -isnot [string] -or $channel.Value -ine $expected) {
		throw "发布渠道与 $expected 不一致，请检查 $Path。"
	}
}

function Assert-DesktopReleaseChannel([string]$Directory, [switch]$Beta) {
	foreach ($name in 'generalupdate.manifest.json', 'update-settings.json') {
		$path = Join-Path $Directory $name
		if (![IO.File]::Exists($path)) { continue }
		$record = [IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop
		Assert-DesktopRecordChannel $record $path -Beta:$Beta
	}
}

function Assert-DesktopPublishRoot([string]$Root, [string]$Runtime, [switch]$Beta, [switch]$Archive) {
	$directory = [IO.DirectoryInfo]::new($Root)
	if ($Beta) { Assert-BetaPublishRoot $Root $Runtime }
	elseif ($directory.Name -like '*-Beta' -or ($directory.Name -match '^(win|linux|osx)-(x64|arm64)$' -and $directory.Parent.Name -like '*-Beta')) {
		throw "正式版不能使用测试版发布目录：$Root"
	}
	# 补传、补做只依赖原归档。正常发布在清理暂存或覆盖基线之前检查已有文件。
	if (!$Archive) {
		foreach ($name in 'OldRelease','StagingRelease') {
			$path = Join-Path $Root $name
			if ([IO.Directory]::Exists($path)) { Assert-DesktopReleaseChannel $path -Beta:$Beta }
		}
	}
}

function Assert-BetaSettings([string]$Stage) {
	$config = Get-Content -LiteralPath (Join-Path $Stage 'update-settings.json') -Raw | ConvertFrom-Json -ErrorAction Stop
	if ($config.Channel -cne 'beta' -or $config.Enabled -isnot [bool] -or !$config.Enabled -or
		$config.AutoInstall -isnot [bool] -or !$config.AutoInstall -or !$config.AppSecretKey) {
		throw '未生成有效的 beta 自动升级配置，请先更新终端源码。'
	}
}

function Assert-DesktopBuildInputs {
	param([string[]]$Projects, [string]$Node, [string]$Root)
	foreach ($path in @($Projects) + $Node) {
		if (-not [IO.File]::Exists($path)) { throw "打包输入缺失：$path" }
	}
	foreach ($command in 'dotnet','tar') {
		if (-not (Get-Command $command -CommandType Application -ErrorAction SilentlyContinue)) { throw "未找到工具：$command" }
	}
	$driveRoot = [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($Root))
	if ($driveRoot.StartsWith('\\')) { return }
	$drive = [IO.DriveInfo]::new($driveRoot)
	if ($drive.IsReady -and $drive.AvailableFreeSpace -lt 5GB) {
		Write-Warning "输出盘可用空间不足 5 GiB，编译、安装包和备份可能占用大量空间。"
	}
}

function Assert-DesktopPublishedFiles {
	param([string]$Directory, [string]$Runtime)
	$windows = $Runtime.StartsWith('win-')
	$suffix = if ($windows) { '.exe' } else { '' }
	$sevenZip = if ($windows) { '7za.exe' } else { '7zz' }
	foreach ($relative in "WarrenqF1.Desktop$suffix", "update/WarrenqF1.Updater$suffix", "WarrenqAIEngine/Launcher/WarrenqAILauncher$suffix",
		"WarrenqAIEngine/node/node$suffix", "WarrenqAIEngine/$sevenZip", 'WarrenqAIEngine/warrenqai/wqfaos.mjs',
		'WarrenqAIEngine/warrenqai/dist.7z', 'WarrenqAIEngine/warrenqai/node_modules.7z') {
		$file = [IO.FileInfo]::new((Join-Path $Directory $relative))
		if (-not $file.Exists -or $file.Length -eq 0) { throw "发布文件缺失或为空：$($file.FullName)" }
	}
}

function Resolve-DesktopPublishRootDirectory {
	param(
		[Parameter(Mandatory)][ValidateSet("linux-arm64", "linux-x64", "osx-arm64", "osx-x64")][string]$RuntimeIdentifier,
		[Parameter(Mandatory)][string]$RepositoryRoot,
		[string]$RootDirectory
	)

	if (-not [string]::IsNullOrWhiteSpace($RootDirectory)) {
		if ($RootDirectory -eq '/' -or $RootDirectory -match '^[a-zA-Z]:[\\/]$') { return $RootDirectory }
		return $RootDirectory.TrimEnd([char[]]@('/', '\'))
	}

	$configPath = Join-Path $PSScriptRoot "win-package/publish-config.json"
	$config = if (Test-Path -LiteralPath $configPath -PathType Leaf) { Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json -ErrorAction Stop } else { $null }
	$baseDirectory = if ($RuntimeIdentifier.StartsWith("linux-")) { [string]$config.LinuxRootDirectory } else { [string]$config.MacOSRootDirectory }
	if ([string]::IsNullOrWhiteSpace($baseDirectory)) { return Join-Path $RepositoryRoot "publish/$RuntimeIdentifier" }

	if ($baseDirectory -ne '/' -and $baseDirectory -notmatch '^[a-zA-Z]:[\\/]$') {
		$baseDirectory = $baseDirectory.TrimEnd([char[]]@('/', '\'))
	}
	if ($baseDirectory -match "(^|[/\\])$([regex]::Escape($RuntimeIdentifier))$") { return $baseDirectory }
	if ($baseDirectory.StartsWith('/')) {
		$trimmedBaseDirectory = $baseDirectory.TrimEnd('/')
		if ([string]::IsNullOrEmpty($trimmedBaseDirectory)) { return "/$RuntimeIdentifier" }
		return "$trimmedBaseDirectory/$RuntimeIdentifier"
	}
	return Join-Path $baseDirectory $RuntimeIdentifier
}

function Test-DesktopUpdateSuffix([uri]$Address) {
	return [Uri]::UnescapeDataString($Address.AbsolutePath).TrimEnd('/') -match '/((win|osx|linux)-(arm64|x64)|linux-arm|[^/]*\.json)$'
}

function Resolve-DesktopOssHost {
	param(
		[Parameter(Mandatory)][ValidateSet("win-x64", "win-arm64", "linux-arm64", "linux-x64", "osx-arm64", "osx-x64")][string]$RuntimeIdentifier,
		[string]$OssHost,
		[bool]$Beta = $false
	)
	if (-not [string]::IsNullOrWhiteSpace($OssHost)) { return $OssHost }
	$configPath = Join-Path $PSScriptRoot "win-package/publish-config.json"
	$config = if (Test-Path -LiteralPath $configPath -PathType Leaf) { Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json -ErrorAction Stop } else { $null }
	$baseAddress = if ($Beta) {
		if ([string]::IsNullOrWhiteSpace([string]$config.TestOssHost)) { "http://10.106.24.49/warrenqf1-updates" } else { ([string]$config.TestOssHost).Trim() }
	} elseif ($null -eq $config -or [string]::IsNullOrWhiteSpace([string]$config.OssHost)) { "https://cloud.gildata.com/gil/upgrade/WarrenQ/WarrenqF1" } else { ([string]$config.OssHost).Trim() }
	$uri = $null
	if ($baseAddress.Length -gt 2048 -or $baseAddress -match '[\x00-\x1f\x7f]' -or
		-not [Uri]::TryCreate($baseAddress, [UriKind]::Absolute, [ref]$uri) -or
		$uri.Scheme -notin @('http', 'https') -or [string]::IsNullOrEmpty($uri.Host) -or
		-not [string]::IsNullOrEmpty($uri.UserInfo) -or -not [string]::IsNullOrEmpty($uri.Query) -or -not [string]::IsNullOrEmpty($uri.Fragment)) {
		throw "升级基础地址无效，请在打包配置中填写不包含账号、查询参数或片段的 HTTP/HTTPS 地址。"
	}
	if (Test-DesktopUpdateSuffix $uri) {
		throw "升级基础地址不能包含平台目录或清单文件名。"
	}
	return $baseAddress.TrimEnd('/') + "/" + $RuntimeIdentifier
}

# 使用与终端登录相同的站点和 ServerNum。服务端只负责核对，清单仍使用打包配置。
function Confirm-DesktopOssHost {
	param([string]$SourceDirectory, [string]$RuntimeIdentifier, [string]$OssHost,
		[bool]$Beta = $false)
	$production = -not $Beta
	$label = if ($production) { '生产环境' } else { '测试环境' }
	$groupKey = if ($production) { 'Servers' } else { 'DebugServers' }
	$index = if ($production) { 0 } else { 1 }
	$name = if ($production) { 'NGFT' } else { 'NGFT-Test' }
	Write-Host "[阶段] 校验$label 升级地址"
	try {
		$configured = Resolve-DesktopOssHost -RuntimeIdentifier $RuntimeIdentifier -OssHost $OssHost -Beta $Beta
		if (!$SourceDirectory) { throw '缺少终端源码目录，无法读取 sites.json。' }
		$sites = [IO.File]::ReadAllText((Join-Path $SourceDirectory 'WarrenqF1/Configs/sites.json')) | ConvertFrom-Json -ErrorAction Stop
		$groups = @($sites.ServerGroups | Where-Object GroupKey -eq $groupKey)
		if ($groups.Count -ne 1) { throw "未找到唯一站点组 $groupKey。" }
		$site = $groups[0].Sites[$index]
		if ($site.Name -cne $name -or $site.Protocol -notin 'http','https' -or !$site.Server -or !$site.Url) { throw "站点 $name 配置无效。" }
		$endpoint = [UriBuilder]::new($site.Protocol, $site.Server, $site.Port, $site.Url).Uri
		$body = @{ServerNum="ServerList_Test$index"; ProductCode='WarrenQ_API'; PlatformType='XFPC'} | ConvertTo-Json -Compress
		$response = Invoke-RestMethod -Method Post -Uri $endpoint -ContentType 'application/json' -Body $body -TimeoutSec 15 -ErrorAction Stop
		if ([string]$response.code -ne '200') { throw 'getserverlist 返回失败。' }
		$nodes = @($response.data.serverlist | Where-Object name -eq 'WarrenqF1Update')
		if ($nodes.Count -ne 1) { throw 'getserverlist 缺少 WarrenqF1Update 或返回了重复节点。' }
		$address = $null
		if (![uri]::TryCreate([string]$nodes[0].value, [UriKind]::Absolute, [ref]$address) -or
			$address.Scheme -notin 'http','https' -or !$address.Host -or $address.UserInfo -or $address.Query -or $address.Fragment -or
			(Test-DesktopUpdateSuffix $address)) { throw 'WarrenqF1Update 不是有效的升级基础地址。' }
		$expected = $address.AbsoluteUri.TrimEnd('/') + '/' + $RuntimeIdentifier
		$actual = [uri]::new($configured, [UriKind]::Absolute)
		if ($actual.UserInfo -or $actual.Query -or $actual.Fragment) { throw 'OssHost 地址无效。' }
		if ($actual.AbsoluteUri.TrimEnd('/') -cne $expected) {
			throw "升级地址不一致。打包配置为 $configured，按 WarrenqF1Update 应为 $expected。"
		}
		Write-Host "$label WarrenqF1Update 校验通过，OssHost = $configured"
		return $configured
	} catch { throw "$label $name 升级地址校验失败，已停止发布。$($_.Exception.Message)" }
}

function Get-MacSparkleDirectory {
	$profileDirectory = [Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)
	if ($profileDirectory) { Join-Path $profileDirectory 'Library/Application Support/WarrenqF1/Sparkle' }
}

function Resolve-MacBinaryDeltaTool {
	if (-not [string]::IsNullOrWhiteSpace($env:MAC_BINARY_DELTA_TOOL)) { return $env:MAC_BINARY_DELTA_TOOL }
	if (-not $IsMacOS) { return }
	$directory = Get-MacSparkleDirectory
	if (-not $directory) { return }
	$tool = Join-Path $directory 'bin/BinaryDelta'
	if (Test-Path -LiteralPath $tool -PathType Leaf) { return $tool }
}

function Install-MacSparkleRelease {
	param([Parameter(Mandatory)][string]$Destination)

	# 版本和 SHA-256 来自 Sparkle 官方发行页面。升级时同步更新两者。
	$version = '2.10.1'
	$sha256 = '1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27'
	$fileName = "Sparkle-$version.tar.xz"
	$source = "https://github.com/sparkle-project/Sparkle/releases/download/$version/$fileName"
	$Destination = [IO.Path]::GetFullPath($Destination)
	$toolPath = Join-Path $Destination 'bin/BinaryDelta'
	if (Test-Path -LiteralPath $toolPath -PathType Leaf) { return $toolPath }

	$parent = [IO.Path]::GetDirectoryName($Destination)
	[void][IO.Directory]::CreateDirectory($parent)
	$work = Join-Path $parent ('.sparkle-download-' + [guid]::NewGuid().ToString('N'))
	[void][IO.Directory]::CreateDirectory($work)
	try {
		$archive = Join-Path $work $fileName
		Write-Host "正在下载 Sparkle $version 官方发行包。"
		Invoke-WebRequest -Uri $source -OutFile $archive -TimeoutSec 120 -MaximumRetryCount 2 -RetryIntervalSec 2 -ErrorAction Stop
		if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $sha256) {
			throw "Sparkle $version 发行包 SHA-256 校验失败。"
		}
		$extracted = Join-Path $work 'extracted'
		[void][IO.Directory]::CreateDirectory($extracted)
		& tar -xf $archive -C $extracted | Out-Host
		if ($LASTEXITCODE -ne 0) { throw "Sparkle 发行包解压失败（退出代码：$LASTEXITCODE）。" }

		$release = @($extracted; Get-ChildItem -LiteralPath $extracted -Directory | ForEach-Object FullName) |
			Where-Object {
				(Test-Path -LiteralPath (Join-Path $_ 'bin/BinaryDelta') -PathType Leaf) -and
				(Test-Path -LiteralPath (Join-Path $_ 'LICENSE') -PathType Leaf)
			} | Select-Object -First 1
		if (-not $release) { throw 'Sparkle 发行包中缺少 bin/BinaryDelta 或 LICENSE。' }
		if (Test-Path -LiteralPath $toolPath -PathType Leaf) { return $toolPath }
		if (Test-Path -LiteralPath $Destination -PathType Container) {
			if (Get-ChildItem -LiteralPath $Destination -Force | Select-Object -First 1) {
				throw "Sparkle 目录已有内容但缺少工具。请检查目录：$Destination"
			}
			[IO.Directory]::Delete($Destination)
		}
		try { [IO.Directory]::Move($release, $Destination) }
		catch [IO.IOException] {
			if (-not (Test-Path -LiteralPath $toolPath -PathType Leaf)) { throw }
		}
		Write-Host "Sparkle 已解压到 $Destination"
		return $toolPath
	}
	finally {
		if ((Resolve-Path -LiteralPath $work).Path -ceq $work) {
			Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Continue
		}
	}
}

function Initialize-MacBinaryDeltaTool {
	$tool = Resolve-MacBinaryDeltaTool
	if ($tool -or -not $IsMacOS) { return $tool }
	try { Install-MacSparkleRelease -Destination (Get-MacSparkleDirectory) }
	catch { Write-Warning "无法自动准备 Sparkle，本次提供全量升级。$($_.Exception.Message)" }
}

function Get-DesktopUpgradeMetadata {
	$type = $env:CLIENT_PUBLISH_UPGRADE_TYPE
	if ($type -cnotin 'mandatory','optional') {
		throw '请选择强制升级或可选升级（CLIENT_PUBLISH_UPGRADE_TYPE 必须为 mandatory 或 optional）。'
	}
	$description = $env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION
	if ([string]::IsNullOrWhiteSpace($description)) {
		throw '请填写升级内容简介（CLIENT_PUBLISH_UPGRADE_DESCRIPTION）。'
	}
	return @{ IsMandatory = ($type -ceq 'mandatory'); Description = $description.Trim() }
}

# 打包机首次接手已上线的版本时，没有可用的差分基线。目标版本更高时交付可直接安装的完整包。
function New-DesktopFullPackage($Source, $Output, $OssHost, $Version, [switch]$Beta, [switch]$Windows) {
	Assert-DesktopReleaseChannel $Source -Beta:$Beta
	$manifest = [IO.File]::ReadAllText((Join-Path $Source 'generalupdate.manifest.json')) | ConvertFrom-Json
	if ($manifest.clientVersion -cne $Version) { throw '完整升级包与目标版本不符。' }
	$extension = if ($Windows) { '.exe' } else { '' }
	$main = 'WarrenqF1.Desktop' + $extension
	$updater = 'WarrenqF1.Updater' + $extension
	if ($manifest.mainAppName -cne $main -or $manifest.updateAppName -cne $updater -or $manifest.updatePath -cne 'update/') {
		throw '完整升级包的主程序或升级器与目标平台不符。'
	}
	foreach ($file in $main, "update/$updater", 'update-settings.json') {
		$item = [IO.FileInfo]::new((Join-Path $Source $file))
		if (!$item.Exists -or !$item.Length) { throw "完整升级包缺少有效的 $file" }
	}
	if (Get-ChildItem -LiteralPath $Source -Recurse -Force -Attributes ReparsePoint | Select-Object -First 1) { throw '完整升级目录中不能包含链接。' }
	[void][IO.Directory]::CreateDirectory($Output)
	$name = "full_v$Version"
	$archive = Join-Path $Output "$name.zip"
	[IO.Compression.ZipFile]::CreateFromDirectory($Source, $archive, [IO.Compression.CompressionLevel]::Optimal, $false)
	$entry = [ordered]@{
		PacketName=$name; Version=$Version; Url=$OssHost.TrimEnd('/') + "/$name.zip"
		Hash=(Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
		Size=[IO.FileInfo]::new($archive).Length; PubTime=[DateTimeOffset]::Now.ToString('o')
	}
	$feed = Join-Path $Output 'oss_config.json'
	Write-MergedDesktopUpgradeFeed $feed (ConvertTo-Json -InputObject $entry -Compress) $feed
}

function Write-MergedDesktopUpgradeFeed {
	param([string]$ExistingPath, [string]$NewJson, [string]$OutputPath, [string]$RecordKey = "PacketName")

	$metadata = Get-DesktopUpgradeMetadata
	$records = [Collections.Generic.List[object]]::new()
	$newKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
	foreach ($isNew in @($false, $true)) {
		$source = if ($isNew) { $OutputPath } else { $ExistingPath }
		if (-not $isNew -and -not (Test-Path -LiteralPath $source)) { continue }
		$json = if ($isNew) { $NewJson } else { [IO.File]::ReadAllText($source) }
		try { $document = [Text.Json.JsonDocument]::Parse($json) }
		catch { throw "升级清单 JSON 无效：$source。$($_.Exception.Message)" }
		try {
			$root = $document.RootElement
			$entries = @(switch ($root.ValueKind) {
				"Array" { $root.EnumerateArray() }
				"Object" { $root }
				default { throw "升级清单必须是 JSON 对象数组：$source" }
			})
			if ($isNew -and $entries.Count -eq 0) { throw "本次生成的升级清单没有记录：$source" }
			foreach ($entry in $entries) {
				if ($entry.ValueKind -ne "Object") { throw "升级清单包含非对象记录：$source" }
				$key = ""
				foreach ($property in $entry.EnumerateObject()) {
					if ($property.Name -ieq $RecordKey -and $property.Value.ValueKind -eq "String") {
						$key = $property.Value.GetString()
						break
					}
				}
				if ($isNew -and ([string]::IsNullOrWhiteSpace($key) -or -not $newKeys.Add($key))) {
					throw "本次生成的升级记录缺少或重复使用 $($RecordKey)：$source"
				}
				$raw = $entry.GetRawText()
				if ($isNew) {
					# 只修改新生成的记录，历史记录保留原始字段与内容。
					$record = $raw | ConvertFrom-Json -ErrorAction Stop
					Add-Member -InputObject $record -NotePropertyMembers $metadata -Force
					$raw = ConvertTo-Json -InputObject $record -Depth 16 -Compress
				}
				$records.Add(@{ Key = $key; IsNew = $isNew; Json = $raw })
			}
		}
		finally { $document.Dispose() }
	}
	$items = foreach ($record in $records) {
		if ($record.IsNew -or -not $newKeys.Contains($record.Key)) { $record.Json }
	}
	[IO.File]::WriteAllText($OutputPath, "[`n" + ($items -join ",`n") + "`n]`n", [Text.UTF8Encoding]::new($false))
}

function Publish-DesktopUpgradePackage {
	param([string]$PreparedPackage, [string]$PackagePath, [string]$PreparedFeed, [string]$FeedPath)

	$backup = $null
	$packageMoved = $false
	try {
		if ([IO.File]::Exists($PackagePath)) {
			$backup = $PackagePath + "." + [guid]::NewGuid().ToString("N") + ".previous"
			[IO.File]::Copy($PackagePath, $backup)
		}
		[IO.File]::Move($PreparedPackage, $PackagePath, $true)
		$packageMoved = $true
		[IO.File]::Move($PreparedFeed, $FeedPath, $true)
	}
	catch {
		if ($packageMoved) {
			if ($backup) { [IO.File]::Move($backup, $PackagePath, $true) }
			else { [IO.File]::Delete($PackagePath) }
		}
		elseif ($backup) { [IO.File]::Delete($backup) }
		throw
	}
	if ($backup) { [IO.File]::Delete($backup) }
}

function Invoke-DesktopDeltaPackage {
	param([string]$Tool, [string]$OldDirectory, [string]$StagingDirectory, [string]$OutputDirectory,
		[string]$OssHost, [string]$CurrentVersion, [string]$NextVersion)

	$output = [IO.Path]::GetFullPath($OutputDirectory)
	$parent = [IO.Path]::GetDirectoryName($output)
	$prepared = Join-Path $parent (".patch-" + [guid]::NewGuid().ToString("N"))
	try {
		# 从已验证的 Windows 1.0.16 基线起，更新器按相对路径定位并复核 SHA-256。
		# 必须依据已安装版本判断。旧版及无法识别的基线仍执行工具默认的哈希冲突检查。
		$deleteOptions = @()
		$manifestPath = Join-Path $OldDirectory 'generalupdate.manifest.json'
		if ([version]$CurrentVersion -ge [version]'1.0.16' -and [IO.File]::Exists($manifestPath)) {
			$baseline = [IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json
			if ($baseline.clientVersion -ceq $CurrentVersion -and $baseline.mainAppName -ceq 'WarrenqF1.Desktop.exe' -and
				$baseline.updateAppName -ceq 'WarrenqF1.Updater.exe' -and $baseline.updatePath -ceq 'update/' -and
				[IO.File]::Exists((Join-Path $OldDirectory 'update/WarrenqF1.Updater.exe'))) {
				$deleteOptions = @('--path-aware-deletes')
			}
		}
		& $Tool --old-dir $OldDirectory --new-dir $StagingDirectory --output-dir $prepared --host $OssHost `
			--current-version $CurrentVersion --next-version $NextVersion --suspicious-files include @deleteOptions
		if ($LASTEXITCODE -ne 0) { throw "GeneralUpdate.Tools.Cmd 执行失败，退出代码：$LASTEXITCODE" }
		$package = "patch_v${CurrentVersion}_to_v${NextVersion}.zip"
		$feed = Join-Path $output "oss_config.json"
		$preparedFeed = Join-Path $prepared "oss_config.json"
		$merged = Join-Path $prepared "merged.json"
		Write-MergedDesktopUpgradeFeed -ExistingPath $feed -NewJson ([IO.File]::ReadAllText($preparedFeed)) -OutputPath $merged
		New-Item -ItemType Directory -Path $output -Force | Out-Null
		Publish-DesktopUpgradePackage -PreparedPackage (Join-Path $prepared $package) -PackagePath (Join-Path $output $package) `
			-PreparedFeed $merged -FeedPath $feed
	}
	finally {
		if (Test-Path -LiteralPath $prepared) {
			if ((Resolve-Path -LiteralPath $prepared).Path -ne $prepared) { throw "差分暂存路径无效：$prepared" }
			Remove-Item -LiteralPath $prepared -Recurse -Force
		}
	}
}
