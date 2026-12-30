# 将当前版本的升级产物和升级清单打包后发布到 Artifactory。
param(
	[Parameter(Mandatory)][string]$RootDirectory,
	[Parameter(Mandatory)][ValidateSet('win-x64','win-arm64','linux-x64','linux-arm64','osx-x64','osx-arm64')][string]$RuntimeIdentifier,
	[Parameter(Mandatory, ParameterSetName='New')][string]$CurrentVersion,
	[Parameter(Mandatory, ParameterSetName='New')][string]$NextVersion,
	[Parameter(ParameterSetName='New')][hashtable]$Installer,
	[Parameter(ParameterSetName='New')][switch]$Beta,
	[Parameter(Mandatory, ParameterSetName='Retry')][switch]$Retry
)

$ErrorActionPreference = 'Stop'
if ([Console]::IsOutputRedirected -and [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
	$OutputEncoding = [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
}
$mac = $RuntimeIdentifier -like 'osx-*'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.Net.Http
. (Join-Path $PSScriptRoot 'publish-openclaw.ps1')

function Assert-UpgradeFile([string]$Path) {
	$item = Get-Item -LiteralPath $Path -Force
	if ($item.PSIsContainer -or $item.Length -le 0 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
		throw "升级文件为空或不是普通文件：$Path"
	}
}

function Assert-MacUpgradeImage([string]$Path, [bool]$FullImage) {
	$requirement = '=anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
	& codesign --verify --strict -R $requirement $Path
	if ($LASTEXITCODE -ne 0) { throw "DMG 的 Developer ID 签名无效：$Path" }
	if ($FullImage) {
		& xcrun stapler validate $Path
		if ($LASTEXITCODE -ne 0) { throw "DMG 的公证票据无效：$Path" }
	}
}

# 归档只公开最新目标，历史差分放在扩展字段中，旧终端仍能识别单条完整升级记录。
function New-DeliveryManifest($History, $Record, $Files) {
	$steps = [Collections.Generic.List[object]]::new()
	$lastMandatory = $null
	foreach ($entry in $History) {
		if ([version]$entry.Version -gt [version]$NextVersion) { throw '不能用旧版本覆盖较新的升级清单。' }
		# 交付只保留最新全量包。缺少差分文件的版本仍参与强制升级判定，旧记录默认强制。
		$prior = $entry.LastMandatoryVersion
		if ($prior -and [version]$prior -lt [version]$NextVersion -and [version]$prior -gt $lastMandatory) {
			$lastMandatory = [version]$prior
		}
		if ([version]$entry.Version -lt [version]$NextVersion -and [version]$entry.Version -gt $lastMandatory -and
			($entry.IsMandatory -isnot [bool] -or $entry.IsMandatory)) {
			$lastMandatory = [version]$entry.Version
		}
		# 生产包须能在空目录直接解压。历史记录参与强制版本判断，但不能引用 ZIP 外的旧补丁。
		if (!$state.Beta -and $entry.Version -cne $NextVersion) { continue }
		if ($mac) {
			$item = $entry.Delta
			if (!$item) { continue }
			$from = $item.FromVersion
		} else {
			if ($entry.PacketName -notmatch '^patch_v(\d+\.\d+\.\d+)_to_v(\d+\.\d+\.\d+)$' -or $Matches[2] -ne $entry.Version) { continue }
			$from = $Matches[1]
			$item = $entry
		}
		$name = [IO.Path]::GetFileName(([Uri]$item.Url).AbsolutePath)
		$path = Join-Path $directory $name
		if (![IO.File]::Exists($path)) { continue }
		$steps.Add([ordered]@{FromVersion=$from; Version=$entry.Version; Url=$item.Url; Hash=$item.Hash; Size=[IO.FileInfo]::new($path).Length})
	}
	if ($mac) {
		$full = $Record
		$length = [IO.FileInfo]::new((Join-Path $directory $Record.PacketName)).Length
		if ($Record.Delta) {
			$name = [IO.Path]::GetFileName(([Uri]$Record.Delta.Url).AbsolutePath)
			Add-Member -InputObject $Record.Delta -NotePropertyName Size -NotePropertyValue ([IO.FileInfo]::new((Join-Path $directory $name)).Length) -Force
		}
	} elseif ($Record.PacketName -ceq "full_v$NextVersion") {
		# 无旧基线时已在本次发布事务内生成完整包。归档时沿用原文件并由外层逐一校验摘要。
		$full = $Record
		$length = [IO.FileInfo]::new((Join-Path $directory "$($Record.PacketName).zip")).Length
		if ($length -ne $Record.Size) { throw '完整升级包大小与清单不一致。' }
	} else {
		$source = Join-Path $RootDirectory 'OldRelease'
		$manifest = [IO.File]::ReadAllText((Join-Path $source 'generalupdate.manifest.json')) | ConvertFrom-Json
		if ($manifest.clientVersion -cne $NextVersion) { throw '待归档的完整目录与目标版本不一致。' }
		foreach ($file in $manifest.mainAppName, ('update/' + $manifest.updateAppName), 'update-settings.json') {
			Assert-UpgradeFile (Join-Path $source $file)
		}
		Assert-DesktopReleaseChannel $source -Beta:([bool]$state.Beta)
		$name = "full_v$NextVersion.zip"
		$path = Join-Path $directory $name
		$tempZip = "$path.$([guid]::NewGuid().ToString('N')).tmp"
		try {
			if (Get-ChildItem -LiteralPath $source -Recurse -Force -Attributes ReparsePoint | Select-Object -First 1) { throw '完整升级目录中不能包含链接。' }
			[IO.Compression.ZipFile]::CreateFromDirectory($source,$tempZip,[IO.Compression.CompressionLevel]::Optimal,$false)
			$hash = (Get-FileHash -LiteralPath $tempZip -Algorithm SHA256).Hash.ToLowerInvariant()
			if ([IO.File]::Exists($path)) {
				Assert-UpgradeFile $path
				if ((Get-FileHash -LiteralPath $path).Hash -ne $hash) { throw "同名全量包内容不同：$path" }
			} else { [IO.File]::Move($tempZip,$path) }
		} finally { [IO.File]::Delete($tempZip) }
		$Files[$name] = $hash
		$length = [IO.FileInfo]::new($path).Length
		$full = $Record.PSObject.Copy()
		$full.PacketName = [IO.Path]::GetFileNameWithoutExtension($name)
		$full.Url = [Uri]::new([Uri]$Record.Url,$name).AbsoluteUri
		$full.Hash = $hash
	}
	if ($lastMandatory -and $Record.IsMandatory -is [bool]) {
		Add-Member -InputObject $full -NotePropertyName LastMandatoryVersion -NotePropertyValue $lastMandatory.ToString() -Force
	}
	Add-Member -InputObject $full -NotePropertyName Size -NotePropertyValue $length -Force
	Add-Member -InputObject $full -NotePropertyName Deltas -NotePropertyValue $steps.ToArray() -Force
	if ($state.Beta) { Add-Member -InputObject $full -NotePropertyName Channel -NotePropertyValue 'beta' -Force }
	return ConvertTo-Json -InputObject @($full) -Depth 8 -Compress
}

function Write-ArchiveFeed($Zip, [string]$Name, [byte[]]$Bytes) {
	$entry = $Zip.CreateEntry($Name, [IO.Compression.CompressionLevel]::Optimal)
	$entry.LastWriteTime = [DateTimeOffset]::new(2000,1,1,0,0,0,[TimeSpan]::Zero)
	$stream = $entry.Open()
	try { $stream.Write($Bytes, 0, $Bytes.Length) } finally { $stream.Dispose() }
}

# 生产站按平台直接解压，运维不再转换清单。补传时也检查封存的 ZIP。
function Assert-ProductionMacArchive([string]$Path) {
	$archive = [IO.Compression.ZipFile]::OpenRead($Path)
	try {
		$digests = foreach ($name in 'mac_app_update.json','oss_config.json') {
			$entries = @($archive.Entries | Where-Object FullName -ceq $name)
			if ($entries.Count -ne 1 -or $entries[0].Length -le 0 -or $entries[0].Length -gt 8MB) {
				throw "正式版 ZIP 根目录缺少唯一有效的 $name，不能直接解压发布。"
			}
			$stream = $entries[0].Open()
			try { (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash } finally { $stream.Dispose() }
		}
		if ($digests[0] -cne $digests[1]) { throw '正式版 ZIP 的新旧清单内容不同。' }
		$reader = [IO.StreamReader]::new($archive.GetEntry('oss_config.json').Open())
		try { $records = $reader.ReadToEnd() | ConvertFrom-Json -NoEnumerate } finally { $reader.Dispose() }
		if ($records -isnot [array] -or $records.Count -ne 1 -or $records[0].Version -cne $NextVersion) {
			throw '正式版 ZIP 清单目标版本不符。'
		}
		$target = $records[0]
		Assert-DesktopRecordChannel $target $Path
		if ($target.IsMandatory -isnot [bool] -or $target.Description -isnot [string] -or [string]::IsNullOrWhiteSpace($target.Description)) {
			throw '正式版 ZIP 缺少升级类型或升级简介。'
		}
		if ($CurrentVersion -ceq '1.0.0' -and !$target.IsMandatory) { throw '从正式 Mac 1.0.0 首次升级必须选择强制升级。' }
		$baseUrl = (Resolve-DesktopOssHost -RuntimeIdentifier $RuntimeIdentifier).TrimEnd('/')
		$fullName = "app_v${CurrentVersion}_to_v$NextVersion.dmg"
		if ($target.PacketName -cne $fullName) { throw '完整 DMG 名称与升级版本不符。' }
		foreach ($item in @($target) + @($target.Delta) + @($target.Deltas)) {
			if ($null -eq $item) { continue }
			$asset = if ($item -eq $target) { $fullName } else {
				if ($item.FromVersion -cne $CurrentVersion -or ($item.Version -and $item.Version -cne $NextVersion)) {
					throw '差分 DMG 版本不正确。'
				}
				"delta_v${CurrentVersion}_to_v$NextVersion-$($item.Hash).delta.dmg"
			}
			$entry = $archive.GetEntry($asset)
			if (!$entry -or $entry.Length -ne $item.Size -or $item.Url -cne "$baseUrl/$asset") {
				throw "正式版 ZIP 缺少升级文件、文件大小不符或下载地址不是正式站：$asset"
			}
		}
	} finally { $archive.Dispose() }
}

function New-UpgradeArchive($Destination) {
	Write-Host '[阶段] 压缩升级文件'
	$feed = if ($mac) { 'mac_app_update.json' } else { 'oss_config.json' }
	$packet = if ($mac) { "app_v${CurrentVersion}_to_v${NextVersion}.dmg" } else { "patch_v${CurrentVersion}_to_v${NextVersion}" }
	$feedPath = Join-Path $directory $feed
	Assert-UpgradeFile $feedPath
	# 本地保留历史清单，交付时仅携带本次版本的二进制文件。
	$bytes = [IO.File]::ReadAllBytes($feedPath)
	$json = [Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xfeff).Trim()
	if (-not $json.StartsWith('[')) { throw "升级清单必须为 JSON 数组：$feed" }
	$history = @($json | ConvertFrom-Json)
	$entries = @($history | Where-Object { $_.Version -ceq $NextVersion -and $_.PacketName -ceq $packet })
	if (!$mac -and !$entries.Count -and $state.Format -eq 'plan-v2') {
		$packet = "full_v$NextVersion"
		$entries = @($history | Where-Object { $_.Version -ceq $NextVersion -and $_.PacketName -ceq $packet })
	}
	$fileName = if ($mac) { $packet } else { "$packet.zip" }
	if ($entries.Count -ne 1) { throw "升级清单缺少唯一匹配记录：$packet" }
	$record = $entries[0]
	$files = [ordered]@{}
	$files[$fileName] = $record.Hash
	if ($mac -and $null -ne $record.Delta) {
		$deltaHash = [string]$record.Delta.Hash
		if ($record.Delta.FromVersion -cne $CurrentVersion -or $deltaHash -notmatch '^[a-f0-9]{64}$') { throw 'macOS 差分记录无效。' }
		$files["delta_v${CurrentVersion}_to_v${NextVersion}-$deltaHash.delta.dmg"] = $deltaHash
	}

	$direct = !$state.Beta -and $state.Format -eq 'plan-v2'
	if ($state.Format -eq 'plan-v2') {
		$delivery = New-DeliveryManifest $history $record $files
		$bytes = [Text.Encoding]::UTF8.GetBytes($delivery)
	}
	$temp = $Destination + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
	try {
		$output = [IO.File]::Open($temp, 'CreateNew', 'Write', 'None')
		try {
			$zip = [IO.Compression.ZipArchive]::new($output, [IO.Compression.ZipArchiveMode]::Create, $true)
			try {
				if (!$direct) { Write-ArchiveFeed $zip $feed $bytes }
				foreach ($name in $files.Keys) {
					$path = Join-Path $directory $name
					Assert-UpgradeFile $path
					if ($mac) { Assert-MacUpgradeImage $path ($name -ceq $fileName) }
					$source = [IO.File]::OpenRead($path)
					try {
						if ($files[$name] -notmatch '^[a-fA-F0-9]{64}$' -or (Get-FileHash -InputStream $source -Algorithm SHA256).Hash -ne $files[$name]) {
							throw "升级文件与清单 SHA-256 不一致：$name"
						}
						$source.Position = 0
						# ZIP 和压缩 DMG 不再二次压缩，避免大文件占用大量 CPU 和内存。
						$entry = $zip.CreateEntry($name, [IO.Compression.CompressionLevel]::NoCompression)
						$entry.LastWriteTime = [DateTimeOffset]::new(2000,1,1,0,0,0,[TimeSpan]::Zero)
						$stream = $entry.Open()
						try { $source.CopyTo($stream) } finally { $stream.Dispose() }
					} finally { $source.Dispose() }
				}
				# 先写升级文件，再写清单。Mac 旧版和新版从 ZIP 根目录读取完全相同的 UTF-8 字节。
				if ($direct) {
					if ($mac) { Write-ArchiveFeed $zip 'mac_app_update.json' $bytes }
					Write-ArchiveFeed $zip 'oss_config.json' $bytes
				}
			} finally { $zip.Dispose() }
		} finally { $output.Dispose() }
		if ($direct -and $mac) { Assert-ProductionMacArchive $temp }
		if ([IO.File]::Exists($Destination)) {
			Assert-UpgradeFile $Destination
			if ((Get-FileHash -LiteralPath $Destination).Hash -ne (Get-FileHash -LiteralPath $temp).Hash) {
				throw "已有同名 ZIP，内容不同，未覆盖：$Destination"
			}
		} else { [IO.File]::Move($temp, $Destination) }
	} finally { [IO.File]::Delete($temp) }
	Write-Host "升级归档：$Destination"
}

function Get-UpgradeBuildDay {
	# 打包机的本地时区可能不同，统一按北京时间切换日期。
	return [DateTimeOffset]::UtcNow.ToOffset([TimeSpan]::FromHours(8)).ToString('yyyyMM.dd', [Globalization.CultureInfo]::InvariantCulture)
}

function Get-UpgradeFolder($Client, $Uri) {
	$response = $Client.GetAsync($Uri).GetAwaiter().GetResult()
	try {
		$status = [int]$response.StatusCode
		if ($status -eq 404) { return $null }
		if ($status -in 408,429,500,502,503,504) { throw [Net.Http.HttpRequestException]::new("目录查询 HTTP $status") }
		if ($status -ne 200) { throw "制品库目录查询失败 HTTP $status，请检查目录读取权限：$Uri" }
		$folder = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json -ErrorAction Stop
		if ($folder.children -isnot [array]) { throw "制品库目录响应无效，未分配编号：$Uri" }
		return $folder
	} finally { $response.Dispose() }
}

function Resolve-UpgradeBuild($Client, $Storage, $Destination, $FileName) {
	$day = Get-UpgradeBuildDay
	# 旧测试版的编号属于原目录，切换上传路径后必须重新分配。旧正式版编号仍可复用。
	$sameDestination = $state.UploadDestination -ceq $Destination -or (!$state.UploadDestination -and !$state.Beta)
	if ($state.UploadBuild -and $sameDestination) {
		$previous = [string]$state.UploadBuild
		if ($previous -cnotmatch '\A[0-9]{6}\.[0-9]{2}\.[0-9]{3}\z') { throw '补传记录中的制品目录编号无效。' }
		# 断网或跨天补传仍用原目录，交给后续 HEAD 核对已上传的同名 ZIP。
		$existing = Get-UpgradeFolder $Client "$Storage/$previous"
		if ($existing -and ($existing.children.Count -eq 0 -or $existing.children.uri -ccontains "/$FileName")) {
			return $previous
		}
		$day = $previous.Substring(0,9)
	}
	$prefix = "/$day."
	$next = 0
	# 只查询编号。直接 PUT ZIP，由 Artifactory 创建父目录。
	$folder = Get-UpgradeFolder $Client $Storage
	foreach ($item in $folder.children) {
		if ($item.folder -eq $true -and $item.uri.StartsWith($prefix, [StringComparison]::Ordinal) -and
			$item.uri.Substring($prefix.Length) -cmatch '\A[0-9]{3}\z') {
			$next = [Math]::Max($next, 1 + [int]$Matches[0])
		}
	}
	if ($next -gt 999) { throw "$RuntimeIdentifier 在 $day 的制品编号已用完（000–999）。" }
	$build = $day + '.' + $next.ToString('D3', [Globalization.CultureInfo]::InvariantCulture)
	# 发送 ZIP 前持久化编号。重试只从受信任的固定仓库地址与此编号拼接目标。
	Add-Member -InputObject $state -NotePropertyName UploadBuild -NotePropertyValue $build -Force
	Add-Member -InputObject $state -NotePropertyName UploadDestination -NotePropertyValue $Destination -Force
	Save-UploadState
	return $build
}

function Get-UpgradeRejectionDetail($Response, [string]$ApiToken) {
	# 只提取仓库的错误消息，避免把代理网页、请求头或凭据写入日志。
	if ($Response.Content.Headers.ContentType.MediaType -eq 'text/html') { return '服务器返回了 HTML，请核查代理或网关日志。' }
	try {
		$body = $Response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
		if (!$body -or $body.Length -gt 32768) { return '' }
		$errorData = $body | ConvertFrom-Json -ErrorAction Stop
		$message = @($errorData.errors)[0].message
		if (!$message) { $message = $errorData.message }
		if ($message -isnot [string] -or !$message.Trim()) { return '' }
		$message = $message.Replace($ApiToken, '[已隐藏]') -replace '[\p{Cc}\p{Cf}]+',' '
		if ($message -match '(?i)authorization|bearer\s|password|token\s*[:=]|api[-_ ]?key|X-JFrog-Art-Api|https?://[^/\s]+@') { return '' }
		return '仓库返回：' + $message.Substring(0, [Math]::Min(500, $message.Length))
	} catch { return '' }
}

function Send-UpgradeArchive($Path, $Hash) {
	Write-Host '[阶段] 上传升级包'
	$updates = if ($state.Beta) { 'Updates-Beta' } else { 'Updates' }
	$base = 'https://repo.gildata.com:443/artifactory'
	$repoPath = "Release_local/WarrenqF1/$updates/$RuntimeIdentifier"
	$destination = "$base/$repoPath"
	$storage = "$base/api/storage/$repoPath"
	$fileName = [IO.Path]::GetFileName($Path)
	$token = Get-OpenClawApiToken
	$handler = [Net.Http.HttpClientHandler]::new()
	$handler.AllowAutoRedirect = $false
	$client = [Net.Http.HttpClient]::new($handler)
	try {
		$client.Timeout = [TimeSpan]::FromMinutes(30)
		$client.DefaultRequestHeaders.Add('X-JFrog-Art-Api', $token)

		for ($attempt = 1; $attempt -le 3; $attempt++) {
			$status = 0
			$response = $null
			$content = $null
			try {
				$build = Resolve-UpgradeBuild $client $storage $destination $fileName
				$url = "$destination/$build/$fileName"
				Write-Host "升级包上传目标：$url"
				$content = [Net.Http.StreamContent]::new([IO.File]::OpenRead($Path))
				$content.Headers.ContentType = [Net.Http.Headers.MediaTypeHeaderValue]::new('application/zip')
				# 对同名制品先核对摘要，网络中断后的重试也能识别上次已成功的上传。
				$operation = 'HEAD 检查同名 ZIP'
				$probe = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Head, $url)
				try {
					$response = $client.SendAsync($probe).GetAwaiter().GetResult()
					if ($response.IsSuccessStatusCode) {
						if ($response.Headers.Contains('X-Checksum-Sha256') -and ($response.Headers.GetValues('X-Checksum-Sha256') -join '') -eq $Hash) {
							Write-Host "[结果] 已核对远端升级包：$url"
							return
						}
						throw "远端已有同名制品且无法确认内容一致，未覆盖：$url"
					}
				} finally { $probe.Dispose() }
				if ([int]$response.StatusCode -eq 404) {
					$response.Dispose()
					$operation = 'PUT 上传 ZIP'
					Write-Host "同名 ZIP 检查返回 HTTP 404，开始 PUT 上传。"
					$put = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Put, $url)
					try {
						$put.Headers.Add('X-Checksum-Sha256', $Hash)
						$put.Headers.Add('If-None-Match', '*')
						$put.Content = $content
						$response = $client.SendAsync($put).GetAwaiter().GetResult()
					} finally { $put.Dispose() }
				}
				$status = [int]$response.StatusCode
				if ($status -in 200,201,204) {
					$type = $response.Content.Headers.ContentType.MediaType
					if ($type -eq 'text/html') { throw '仓库返回了网页，请检查认证和代理配置。' }
					if ($type -match 'json') {
						$result = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
						if ($result.errors -or ($result.checksums.sha256 -and $result.checksums.sha256 -ne $Hash)) {
							throw 'Artifactory 返回了错误或不匹配的 SHA-256。'
						}
					}
					if ($response.Headers.Contains('X-Checksum-Sha256') -and ($response.Headers.GetValues('X-Checksum-Sha256') -join '') -ne $Hash) {
						throw 'Artifactory 返回的 SHA-256 不匹配。'
					}
					Write-Host "[结果] 升级包已上传：$url"
					return
				}
				if ($status -notin 408,409,412,429,500,502,503,504) {
					$detail = Get-UpgradeRejectionDetail $response $token
					$hint = if ($operation.StartsWith('HEAD')) { '未发送 ZIP，请核对文件读取权限。' } else { '请核对上传账号对目标路径的部署权限及仓库策略。' }
					throw "Artifactory $operation 失败 HTTP $status，$url。$detail $hint"
				}
			} catch [Net.Http.HttpRequestException], [OperationCanceledException] {
				$status = '网络异常或超时'
			} finally {
				if ($content) { $content.Dispose() }
				if ($response) { $response.Dispose() }
			}
			if ($attempt -eq 3) { throw "Artifactory 上传失败（$status），已尝试 3 次。" }
			Write-Host "Artifactory 暂时不可用（$status），即将重试。"
			Start-Sleep -Seconds (2 * $attempt)
		}
	} finally { $client.Dispose() }
}

$directory = Join-Path ([IO.Path]::GetFullPath($RootDirectory)) 'OutputPatchPackage'
$pending = Join-Path $directory ".$RuntimeIdentifier.upload.json"
$installation = Join-Path $directory ".$RuntimeIdentifier.installer.json"
function Save-UploadState {
	$tmp = $pending + '.tmp'
	[IO.File]::WriteAllText($tmp, ($state | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
	if ([IO.File]::Exists($pending)) {
		[IO.File]::Replace($tmp, $pending, "$pending.bak")
		[IO.File]::Delete("$pending.bak")
	}
	else { [IO.File]::Move($tmp, $pending) }
}

$lock = [IO.File]::Open((Join-Path $RootDirectory ".$RuntimeIdentifier.upload.lock"), 'OpenOrCreate', 'ReadWrite', 'None')
try {
	$uploaded = [IO.File]::Exists($installation)
	if ($uploaded -and [IO.File]::Exists($pending)) { throw '同时存在上传和安装包记录，请核对发布目录。' }
	if ($Retry) {
		$recordPath = if ($uploaded) { $installation } else { $pending }
		Assert-UpgradeFile $recordPath
		$state = [IO.File]::ReadAllText($recordPath) | ConvertFrom-Json
		if ($uploaded -and (!$state.Installer -or !$state.Hash)) { throw '安装包恢复记录无效。' }
		$CurrentVersion = $state.Current
		$NextVersion = $state.Next
	} else {
		if ([IO.File]::Exists($pending)) { throw "上次升级包尚未上传，请先补传：$pending" }
		if ($uploaded) { throw '上次安装包尚未完成，请先补做安装包。' }
		$state = [pscustomobject]@{ Current=$CurrentVersion; Next=$NextVersion; Format='plan-v2'; Hash=''; Installer=$Installer; Beta=$Beta.IsPresent }
	}
	# 补传与补做使用原发布渠道。旧版正式记录没有 Beta 字段。
	. (Join-Path $PSScriptRoot 'publish-root-config.ps1')
	if ($state.PSObject.Properties['Beta'] -and $state.Beta -isnot [bool]) { throw '发布记录渠道字段无效。' }
	Assert-DesktopPublishRoot $RootDirectory $RuntimeIdentifier -Beta:([bool]$state.Beta) -Archive
	foreach ($version in $CurrentVersion, $NextVersion) {
		if ($version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+$') { throw "升级版本号无效：$version" }
	}
	if ([version]$NextVersion -le [version]$CurrentVersion) {
		throw '升级版本或平台无效。'
	}
	if (-not $Retry) { Save-UploadState }
	$archive = Join-Path $directory "$RuntimeIdentifier-$NextVersion.zip"
	# 旧补传记录缺少归档格式时，重新验证原始 DMG、签名和票据，并核对原 ZIP。
	if (-not $state.Hash -or ($mac -and $state.Format -notin 'dmg','plan-v2')) {
		New-UpgradeArchive $archive
		$hash = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
		if ($state.Hash -and $state.Hash -ne $hash) { throw "待上传 ZIP 已改变：$archive" }
		$state.Hash = $hash
		if ($mac -and $state.Format -ne 'plan-v2') { Add-Member -InputObject $state -NotePropertyName Format -NotePropertyValue 'dmg' -Force }
		Save-UploadState
	} else {
		Assert-UpgradeFile $archive
		if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $state.Hash) { throw "待上传 ZIP 已改变：$archive" }
	}
	if ($Retry) {
		# 旧任务可能没有 Format 或使用 dmg，所有尚未上传的正式 Mac 包都须满足直接解压条件。
		if (!$uploaded -and $mac -and !$state.Beta) {
			try { Assert-ProductionMacArchive $archive }
			catch { throw [IO.InvalidDataException]::new("正式 Mac 补传校验失败，请核对打包配置和原始产物。旧单清单包需重新打包。$($_.Exception.Message)", $_.Exception) }
		}
		# 重试可能来自人工复制的目录，须核对已封存清单，不能只信任务记录。
		$zip = [IO.Compression.ZipFile]::OpenRead($archive)
		try {
			$feed = if ($mac) { 'mac_app_update.json' } else { 'oss_config.json' }
			$entry = $zip.GetEntry($feed)
			if (!$entry -or !$entry.Length -or $entry.Length -gt 8MB) { throw '升级归档缺少有效清单。' }
			$reader = [IO.StreamReader]::new($entry.Open())
			try { $records = @($reader.ReadToEnd() | ConvertFrom-Json -ErrorAction Stop) } finally { $reader.Dispose() }
			if (!$records.Count) { throw '升级归档的清单为空。' }
			foreach ($record in $records) { Assert-DesktopRecordChannel $record $archive -Beta:([bool]$state.Beta) }
		} finally { $zip.Dispose() }
	}
	if (-not $uploaded) {
		Send-UpgradeArchive $archive $state.Hash
		if (!$state.Installer) {
			[IO.File]::Delete($pending)
			return
		}
		# 上传成功是独立提交点。后续安装失败不回滚升级版本，也不重复上传。
		[IO.File]::Move($pending,$installation)
		$uploaded = $true
	}
	& (Join-Path $PSScriptRoot 'complete-upgrade-installer.ps1') -RootDirectory $RootDirectory -RuntimeIdentifier $RuntimeIdentifier -Archive $archive -State $state -Retry:$Retry
	[IO.File]::Delete($installation)
} catch {
	if ($_.Exception -is [IO.InvalidDataException]) { throw }
	if ($uploaded) {
		throw "升级包已上传，安装包未完成：$($_.Exception.Message) 可使用 publish-upgrade-archive.ps1 -Retry -RuntimeIdentifier $RuntimeIdentifier -RootDirectory '$RootDirectory' 单独补做安装包。"
	}
	throw "升级归档或上传未完成：$($_.Exception.Message) 可使用 publish-upgrade-archive.ps1 -Retry -RuntimeIdentifier $RuntimeIdentifier -RootDirectory '$RootDirectory' 补传。"
} finally { $lock.Dispose() }
