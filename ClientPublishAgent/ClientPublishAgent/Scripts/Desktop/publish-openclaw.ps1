function Get-OpenClawExecutable {
	param(
		[Parameter(Mandatory)]
		[string[]]$Names,

		[Parameter(Mandatory)]
		[string]$DisplayName
	)

	$command = Get-Command -Name $Names -CommandType Application -ErrorAction SilentlyContinue |
		Select-Object -First 1
	if ($null -eq $command) {
		throw "未找到 $DisplayName 可执行文件。"
	}

	return $command.Source
}

function Get-OpenClaw7ZipExecutable {
	param(
		[Parameter(Mandatory)]
		[string]$RuntimeIdentifier,
		[switch]$BundledOnly
	)

	$isCurrentWindows = [System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([System.Runtime.InteropServices.OSPlatform]::Windows)
	$bundledFileName = switch ($RuntimeIdentifier) {
		"win-x64" { "win-7za.exe"; break }
		"win-arm64" { "win-7za.exe"; break }
		"osx-arm64" { "mac-7zz"; break }
		"osx-x64" { "mac-7zz"; break }
		"linux-arm" { "linuxarm-7zz"; break }
		"linux-arm64" { "linuxarm64-7zz"; break }
		"linux-x64" { "linux-x86-x64-7zz"; break }
		default { throw "未提供运行时 $RuntimeIdentifier 对应的 7-Zip 可执行文件。" }
	}
	$repositoryDirectory = if ([string]::IsNullOrWhiteSpace($env:CLIENT_PUBLISH_SOURCE_DIRECTORY)) { Split-Path -Path $PSScriptRoot -Parent } else { Split-Path -Path ([System.IO.Path]::GetFullPath($env:CLIENT_PUBLISH_SOURCE_DIRECTORY)) -Parent }
	$bundledExecutable = Join-Path (Join-Path $repositoryDirectory "Dependency\7z") $bundledFileName
	if (Test-Path -Path $bundledExecutable -PathType Leaf) {
		if (-not $isCurrentWindows) {
			& chmod +x $bundledExecutable
			if ($LASTEXITCODE -ne 0) {
				throw "无法设置 7-Zip 可执行权限：$bundledExecutable"
			}
		}
		return $bundledExecutable
	}

	if ($BundledOnly) { throw "未找到目标运行时 $RuntimeIdentifier 的 7-Zip 可执行文件：$bundledExecutable" }

	$candidates = [System.Collections.Generic.List[string]]::new()
	if (-not [string]::IsNullOrWhiteSpace($env:SEVEN_ZIP_PATH)) {
		$candidates.Add($env:SEVEN_ZIP_PATH)
	}

	$currentDirectory = (Get-Location).Path
	$fileNames = if ($isCurrentWindows) { "7z.exe", "7za.exe", "7z", "7za" } else { "7z", "7za" }
	foreach ($fileName in $fileNames) {
		$candidates.Add((Join-Path $currentDirectory $fileName))
	}

	$command = Get-Command -Name 7z, 7za -CommandType Application -ErrorAction SilentlyContinue |
		Select-Object -First 1
	if ($null -ne $command) {
		$candidates.Add($command.Source)
	}

	if ($isCurrentWindows) {
		foreach ($programFilesDirectory in $env:ProgramFiles, ${env:ProgramFiles(x86)}) {
			if (-not [string]::IsNullOrWhiteSpace($programFilesDirectory)) {
				$candidates.Add((Join-Path $programFilesDirectory "7-Zip\7z.exe"))
			}
		}
	}

	foreach ($candidate in $candidates) {
		if (-not $isCurrentWindows -and $candidate.EndsWith(".exe", [System.StringComparison]::OrdinalIgnoreCase)) {
			continue
		}
		if (Test-Path -Path $candidate -PathType Leaf) {
			return $candidate
		}
	}

	throw "未找到适用于当前系统的 7-Zip。请设置 SEVEN_ZIP_PATH，或安装 7-Zip 并将 7z/7za 加入 PATH。"
}

function Download-OpenClawArtifact {
	param(
		[Parameter(Mandatory)]
		[string]$Url,

		[Parameter(Mandatory)]
		[string]$DestinationPath,

		[Parameter(Mandatory)]
		[string]$ApiToken,

		[Parameter(Mandatory)]
		[string]$CurlExecutable
	)

	$partialPath = "$DestinationPath.$([guid]::NewGuid().ToString('N')).part"
	Write-Host "开始下载制品：$Url"
	$curlArguments = @(
		"--fail",
		"--location",
		"--retry", "3",
		"--connect-timeout", "30",
		"--max-time", "1800",
		"--silent",
		"--show-error",
		"--header", "X-JFrog-Art-Api: $ApiToken",
		"--output", $partialPath,
		$Url
	)
	try {
		& $CurlExecutable @curlArguments
		if ($LASTEXITCODE -ne 0) {
			throw "下载制品失败：$Url（curl 退出代码：$LASTEXITCODE）。请结合上方 curl 错误检查制品仓库权限、令牌及网络；不要公开令牌。"
		}
		if (-not [IO.File]::Exists($partialPath) -or [IO.FileInfo]::new($partialPath).Length -eq 0) {
			throw "下载的制品为空：$Url"
		}
		Move-Item -LiteralPath $partialPath -Destination $DestinationPath -Force -ErrorAction Stop
	} finally {
		[IO.File]::Delete($partialPath)
	}
}

function Get-OpenClawApiToken {
	$apiToken = $env:ARTIFACTORY_API_TOKEN
	if ([string]::IsNullOrWhiteSpace($apiToken)) {
		throw "未设置 Artifactory API 令牌。请设置环境变量 ARTIFACTORY_API_TOKEN。"
	}

	return $apiToken
}

function Should-Download-OpenClawArtifact {
	param(
		[Parameter(Mandatory)]
		[string]$ArchivePath,
		[Nullable[bool]]$Redownload = $null
	)

	if (-not [IO.File]::Exists($ArchivePath) -or [IO.FileInfo]::new($ArchivePath).Length -eq 0) {
		Write-Host "缓存不存在，将下载制品：$ArchivePath"
		return $true
	}

	if ($Redownload -eq $true) {
		Write-Host "下载参数指定重新下载制品：$ArchivePath"
		return $true
	}

	Write-Host "使用已有压缩包：$ArchivePath"
	return $false
}

function Get-OpenClawArtifactDirectory {
	param([Parameter(Mandatory)][string]$OutputRoot, [ValidateSet('Test','Production')][string]$ArtifactEnvironment = 'Test')
	# 与 TaskCatalog.GetDesktopArtifactDirectory 一致，只去掉平台架构目录。
	$directory = [IO.DirectoryInfo]::new($OutputRoot)
	if ($directory.Name -match '^(win|osx|linux)-(x64|arm64)$' -and $directory.Parent) {
		$directory = $directory.Parent
	}
	$cache = Join-Path $directory.FullName 'OpenClaw'
	if ($ArtifactEnvironment -eq 'Production') { return Join-Path $cache 'Production' }
	return $cache
}

function Get-OpenClawArtifactSource {
	param([Parameter(Mandatory)][string]$ArtifactDirectory, [ValidateSet('Test','Production')][string]$ArtifactEnvironment = 'Test')
	# 两个环境的 node_modules 同名，拒绝向另一环境的共享目录写入或从中读取。
	$production = $ArtifactEnvironment -eq 'Production'
	if (([IO.DirectoryInfo]::new($ArtifactDirectory).Name -eq 'Production') -ne $production) {
		throw "共享依赖目录与所选环境 $ArtifactEnvironment 不匹配：$ArtifactDirectory"
	}
	if ($production) {
		return @{
			Label = '生产环境'
			OpenClawUrl = 'https://repo.gildata.com/artifactory/Release_local/ai-data-agent/openclaw/openclaw-master.tgz'
			NodeModulesUrl = 'https://repo.gildata.com/artifactory/Release_local/ai-data-agent/node_modules/node_modules.7z'
		}
	}
	return @{
		Label = '测试环境'
		OpenClawUrl = 'https://repo.gildata.com/artifactory/Test_local/ai-data-agent/openclaw/openclaw-release.tgz'
		NodeModulesUrl = 'https://repo.gildata.com/artifactory/Test_local/ai-data-agent/node_modules/node_modules.7z'
	}
}

function Import-LegacyOpenClawArchive {
	param([Parameter(Mandatory)][string]$ArchivePath)
	$target = [IO.FileInfo]::new($ArchivePath)
	if ($target.Exists -and $target.Length -gt 0) { return }

	# 每个文件独立选取最新的非空旧缓存。已有共享文件优先，旧目录保留不动。
	$base = $target.Directory.Parent.FullName
	$latest = $null
	foreach ($runtime in 'win-x64', 'win-arm64', 'osx-x64', 'osx-arm64', 'linux-x64', 'linux-arm64') {
		$candidate = [IO.FileInfo]::new((Join-Path $base "$runtime/OpenClaw/$($target.Name)"))
		if ($candidate.Exists -and $candidate.Length -gt 0 -and
			($null -eq $latest -or $candidate.LastWriteTimeUtc -gt $latest.LastWriteTimeUtc)) {
			$latest = $candidate
		}
	}
	if (-not $latest) { return }

	[void][IO.Directory]::CreateDirectory($target.DirectoryName)
	$partial = "$ArchivePath.$([guid]::NewGuid().ToString('N')).part"
	try {
		[IO.File]::Copy($latest.FullName, $partial)
		$target.Refresh()
		if ($target.Exists -and $target.Length -gt 0) { return }
		Move-Item -LiteralPath $partial -Destination $target.FullName -Force -ErrorAction Stop
		Write-Host "已复制旧缓存到共享目录：$($latest.FullName) → $($target.FullName)"
	} finally {
		[IO.File]::Delete($partial)
	}
}

function Sync-OpenClawArchives {
	param(
		[Parameter(Mandatory)][string]$ArtifactDirectory,
		[Nullable[bool]]$DownloadOpenClaw = $null,
		[Nullable[bool]]$DownloadNodeModules = $null,
		[ValidateSet('Test','Production')][string]$ArtifactEnvironment = 'Test'
	)
	$repository = Get-OpenClawArtifactSource $ArtifactDirectory $ArtifactEnvironment
	$openClawArchivePath = Join-Path $artifactDirectory ([IO.Path]::GetFileName($repository.OpenClawUrl))
	$nodeModulesArchivePath = Join-Path $artifactDirectory "node_modules.7z"
	Write-Host '[阶段] 准备共享依赖'
	Write-Host "共享依赖目录（$($repository.Label)）：$ArtifactDirectory"
	[void][IO.Directory]::CreateDirectory($ArtifactDirectory)
	# 旧版架构目录只存放测试制品，生产环境缺失时必须从 Release_local 下载。
	if ($ArtifactEnvironment -eq 'Test') {
		if (-not $DownloadOpenClaw) { Import-LegacyOpenClawArchive $openClawArchivePath }
		if (-not $DownloadNodeModules) { Import-LegacyOpenClawArchive $nodeModulesArchivePath }
	}
	$downloadOpenClawPackage = Should-Download-OpenClawArtifact -ArchivePath $openClawArchivePath -Redownload $DownloadOpenClaw
	$downloadNodeModulesPackage = Should-Download-OpenClawArtifact -ArchivePath $nodeModulesArchivePath -Redownload $DownloadNodeModules
	if ($downloadOpenClawPackage -or $downloadNodeModulesPackage) {
		$apiToken = Get-OpenClawApiToken
		$curlNames = if ([System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([System.Runtime.InteropServices.OSPlatform]::Windows)) { "curl.exe", "curl" } else { "curl" }
		$curlExecutable = Get-OpenClawExecutable -Names $curlNames -DisplayName "curl"
		if ($downloadOpenClawPackage) {
			Write-Host '[阶段] 下载 OpenClaw'
			Download-OpenClawArtifact -Url $repository.OpenClawUrl -DestinationPath $openClawArchivePath -ApiToken $apiToken -CurlExecutable $curlExecutable
		}
		if ($downloadNodeModulesPackage) {
			Write-Host '[阶段] 下载 node_modules'
			Download-OpenClawArtifact -Url $repository.NodeModulesUrl -DestinationPath $nodeModulesArchivePath -ApiToken $apiToken -CurlExecutable $curlExecutable
		}
	}
}

function Assert-OpenClawArchives {
	param([Parameter(Mandatory)][string]$ArtifactDirectory, [ValidateSet('Test','Production')][string]$ArtifactEnvironment = 'Test')
	$repository = Get-OpenClawArtifactSource $ArtifactDirectory $ArtifactEnvironment
	foreach ($name in ([IO.Path]::GetFileName($repository.OpenClawUrl)), 'node_modules.7z') {
		$path = Join-Path $ArtifactDirectory $name
		if (-not [IO.File]::Exists($path) -or [IO.FileInfo]::new($path).Length -eq 0) {
			throw "共享压缩包缺失或为空：$path"
		}
	}
}

function Get-OpenClawTreeHash([string]$Directory) {
	$entries = foreach ($file in Get-ChildItem -LiteralPath $Directory -File -Recurse -Force | Sort-Object FullName) {
		$file.FullName.Substring($Directory.Length) + ':' + (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
	}
	$hash = [Security.Cryptography.SHA256]::Create()
	try { return [Convert]::ToBase64String($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes(($entries -join [char]10)))) }
	finally { $hash.Dispose() }
}

function New-OpenClawPackage($OpenClawArchivePath, $OpenClawExtractDirectory, $SevenZipExecutable) {
	$tarNames = if ([System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([System.Runtime.InteropServices.OSPlatform]::Windows)) { "tar.exe", "tar" } else { "tar" }
	$tarExecutable = Get-OpenClawExecutable -Names $tarNames -DisplayName "tar"
	New-Item -ItemType Directory -Path $openClawExtractDirectory -Force | Out-Null
	Write-Host "正在解压 OpenClaw 运行包：$openClawArchivePath"
	& $tarExecutable -xzf $openClawArchivePath -C $openClawExtractDirectory
	if ($LASTEXITCODE -ne 0) {
		throw "解压 OpenClaw 运行包失败：$openClawArchivePath"
	}

	$packageDirectory = Join-Path $openClawExtractDirectory "package"
	$distDirectory = Join-Path $packageDirectory "dist"
	$distArchivePath = Join-Path $packageDirectory "dist.7z"
	if (-not (Test-Path -Path $distDirectory -PathType Container)) {
		throw "OpenClaw 运行包不包含 dist 目录：$distDirectory"
	}
	$distFiles = @(Get-ChildItem -LiteralPath $distDirectory -Recurse -File -Force | Select-Object -First 1)
	if ($distFiles.Count -eq 0) {
		throw "OpenClaw dist 目录为空，无法生成有效归档：$distDirectory"
	}

	Write-Host "正在压缩 OpenClaw dist 目录：$distArchivePath"
	$distInputPath = Join-Path $distDirectory "*"
	& $sevenZipExecutable a $distArchivePath $distInputPath -t7z -mx=5 -mmt -mtm=off -y | Out-Host
	if ($LASTEXITCODE -ne 0) {
		throw "压缩 OpenClaw dist 目录失败：$distDirectory"
	}
	if (-not (Test-Path -Path $distArchivePath -PathType Leaf)) {
		throw "压缩 OpenClaw dist 目录后未生成归档：$distArchivePath"
	}
	$distArchive = Get-Item -Path $distArchivePath
	if ($distArchive.Length -le 0) {
		throw "生成的 OpenClaw dist 归档为空：$distArchivePath"
	}
	& $sevenZipExecutable t $distArchivePath -y | Out-Host
	if ($LASTEXITCODE -ne 0) {
		throw "生成的 OpenClaw dist 归档校验失败：$distArchivePath"
	}
	Remove-Item -Path $distDirectory -Recurse -Force

	$workerEntryScript = Join-Path $packageDirectory "wqfaos.mjs"
	if (-not (Test-Path -Path $workerEntryScript -PathType Leaf)) {
		throw "OpenClaw 运行包不包含 Worker 入口脚本：$workerEntryScript"
	}
}

function Copy-PreparedOpenClaw($ArtifactDirectory, $SevenZipExecutable, $AiServiceDirectory, [ValidateSet('Test','Production')][string]$ArtifactEnvironment = 'Test') {
	$repository = Get-OpenClawArtifactSource $ArtifactDirectory $ArtifactEnvironment
	# 同一台机器上的两个架构只加工一次。锁随进程退出释放，临时目录不作为缓存读取。
	$deadline = [DateTime]::UtcNow.AddMinutes(10)
	$lockPath = Join-Path $ArtifactDirectory '.prepare.lock'
	while ($true) {
		try {
			$lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
			break
		} catch [IO.IOException] {
			if ([DateTime]::UtcNow -gt $deadline) { throw "等待共享依赖超时：$lockPath" }
			Start-Sleep -Milliseconds 250
		}
	}
	try {
		$source = Join-Path $ArtifactDirectory ([IO.Path]::GetFileName($repository.OpenClawUrl))
		$node = Join-Path $ArtifactDirectory 'node_modules.7z'
		$key = 'v1-mx5-mtmoff-' + (Get-FileHash -LiteralPath $source).Hash + '-' + (Get-FileHash -LiteralPath $SevenZipExecutable).Hash
		$nodeHash = (Get-FileHash -LiteralPath $node).Hash
		$prepared = Join-Path $ArtifactDirectory 'prepared'
		$package = Join-Path $prepared 'package'
		$metadata = Join-Path $prepared 'cache.json'
		$state = $null
		if ([IO.File]::Exists($metadata)) {
			try { $state = [IO.File]::ReadAllText($metadata) | ConvertFrom-Json -ErrorAction Stop }
			catch { Write-Warning '加工缓存记录损坏，将重新校验和生成。' }
		}
		if ($state.Node -ne $nodeHash) {
			& $SevenZipExecutable t $node -y | Out-Host
			if ($LASTEXITCODE -ne 0) { throw 'node_modules 校验失败，请勾选重新下载 node_modules。' }
		}
		$hit = $state.Key -ceq $key -and [IO.File]::Exists((Join-Path $package 'dist.7z')) -and
			[IO.File]::Exists((Join-Path $package 'wqfaos.mjs')) -and $state.Tree -ceq (Get-OpenClawTreeHash $package)
		if (-not $hit) {
			$temp = Join-Path $ArtifactDirectory ('.prepare-' + [guid]::NewGuid().ToString('N'))
			try {
				New-OpenClawPackage $source $temp $SevenZipExecutable
				$tree = Get-OpenClawTreeHash (Join-Path $temp 'package')
				@{ Key=$key; Tree=$tree; Node=$nodeHash } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $temp 'cache.json') -Encoding utf8
				$previous = "$temp.previous"
				if ([IO.Directory]::Exists($prepared)) {
					if (-not [IO.File]::Exists($metadata) -or ((Get-Item -LiteralPath $prepared -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
						throw "已有非缓存目录，请检查：$prepared"
					}
					[IO.Directory]::Move($prepared, $previous)
				}
				try { [IO.Directory]::Move($temp, $prepared) }
				catch {
					if ([IO.Directory]::Exists($previous)) { [IO.Directory]::Move($previous, $prepared) }
					throw
				}
				if ([IO.Directory]::Exists($previous)) { Remove-Item -LiteralPath $previous -Recurse -Force -ErrorAction Continue }
			} finally {
				if ([IO.Directory]::Exists($temp)) { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction Continue }
			}
		} else {
			Write-Host '复用已校验的 OpenClaw 加工缓存，跳过解压和压缩。'
			if ($state.Node -ne $nodeHash) {
				$state.Node = $nodeHash
				$state | ConvertTo-Json | Set-Content -LiteralPath $metadata -Encoding utf8
			}
		}
		if (Test-Path -LiteralPath $AiServiceDirectory) { Remove-Item -LiteralPath $AiServiceDirectory -Recurse -Force }
		[void][IO.Directory]::CreateDirectory($AiServiceDirectory)
		Get-ChildItem -LiteralPath $package -Force | Copy-Item -Destination $AiServiceDirectory -Force -Recurse
		Copy-Item -LiteralPath $node -Destination (Join-Path $AiServiceDirectory 'node_modules.7z') -Force
	} finally { $lock.Dispose() }
}

function Install-OpenClawRuntime {
	param(
		[Parameter(Mandatory)]
		[string]$PublishDirectory,

		[Parameter(Mandatory)]
		[string]$AiServiceDirectory,

		[Parameter(Mandatory)]
		[string]$RuntimeIdentifier,
		[Nullable[bool]]$DownloadOpenClaw = $null,
		[Nullable[bool]]$DownloadNodeModules = $null,
		[Nullable[bool]]$RefreshOpenClaw = $null,
		[Nullable[bool]]$RefreshNodeModules = $null,
		[string]$PreparedArtifactDirectory,
		[ValidateSet('Test','Production')][string]$ArtifactEnvironment = 'Test'
	)

	if ($PreparedArtifactDirectory) {
		$artifactDirectory = $PreparedArtifactDirectory
		Assert-OpenClawArchives $artifactDirectory $ArtifactEnvironment
	} else {
		$artifactDirectory = Get-OpenClawArtifactDirectory -OutputRoot (Split-Path -Path $PublishDirectory -Parent) -ArtifactEnvironment $ArtifactEnvironment
		if ($null -ne $RefreshOpenClaw -or $null -ne $RefreshNodeModules) {
			if ($null -eq $RefreshOpenClaw -or $null -eq $RefreshNodeModules) { throw "必须同时指定 OpenClaw 和 node_modules 的下载选项。" }
			Sync-OpenClawArchives $artifactDirectory $RefreshOpenClaw $RefreshNodeModules $ArtifactEnvironment
		} else {
			Sync-OpenClawArchives $artifactDirectory $DownloadOpenClaw $DownloadNodeModules $ArtifactEnvironment
			if ($null -ne $DownloadOpenClaw -and -not [bool]$DownloadOpenClaw) {
				Write-Host "未选择下载 OpenClaw 运行包，跳过解压和 dist 压缩。"
				return
			}
		}
	}
	$compressionRuntimeIdentifier = $RuntimeIdentifier
	if ($RuntimeIdentifier.StartsWith("linux-", [System.StringComparison]::Ordinal)) {
		if ([System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([System.Runtime.InteropServices.OSPlatform]::Windows)) {
			$compressionRuntimeIdentifier = "win-x64"
		} else {
			$compressionRuntimeIdentifier = switch ([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()) {
				"Arm64" { "linux-arm64"; break }
				"X64" { "linux-x64"; break }
				"Arm" { "linux-arm"; break }
				default { throw "当前系统处理器架构不支持 Linux 7-Zip 压缩。" }
			}
		}
	}
	$sevenZipExecutable = Get-OpenClaw7ZipExecutable -RuntimeIdentifier $compressionRuntimeIdentifier
	Write-Host '[阶段] 部署 OpenClaw 和 Node'
	Copy-PreparedOpenClaw $artifactDirectory $sevenZipExecutable $AiServiceDirectory $ArtifactEnvironment
	$engineDirectory = Split-Path -Path $AiServiceDirectory -Parent
	$sevenZipTargetPath = Join-Path $engineDirectory $(if ($RuntimeIdentifier -like "win-*") { "7za.exe" } else { "7zz" })
	$sevenZipRuntimeExecutable = $sevenZipExecutable
	if ($compressionRuntimeIdentifier -ne $RuntimeIdentifier) {
		$sevenZipRuntimeExecutable = Get-OpenClaw7ZipExecutable -RuntimeIdentifier $RuntimeIdentifier -BundledOnly
	}
	Copy-Item -Path $sevenZipRuntimeExecutable -Destination $sevenZipTargetPath -Force
	if (-not [System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([System.Runtime.InteropServices.OSPlatform]::Windows)) {
		& chmod +x $sevenZipTargetPath
		if ($LASTEXITCODE -ne 0) {
			throw "无法设置随 WarrenqAI 发布的 7-Zip 可执行权限：$sevenZipTargetPath"
		}
	}

}
