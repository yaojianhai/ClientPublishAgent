param(
	[ValidateSet("osx-arm64", "osx-x64")]
	[string]$RuntimeIdentifier,
	[string]$CurrentVersion,
	[string]$NextVersion,
	[string]$OssHost,
	[string]$RootDirectory,
	[string]$SourceDirectory = $env:CLIENT_PUBLISH_SOURCE_DIRECTORY,
	[bool]$BackupStagingRelease = $true,
	[ref]$DeferredUpload,
	[string]$SigningIdentity = $env:APPLE_SIGNING_IDENTITY,
	[string]$NotaryKeychainProfile = $env:APPLE_NOTARY_PROFILE,
	[string]$BundleIdentifier = "com.gildata.warrenqf1",
	[string]$InstallerOutputDirectory,
	[string]$ResumeDmgNotarization,
	[ValidateSet('Test','Production')][string]$ArtifactEnvironment = 'Test',
	[switch]$Beta
)

$ErrorActionPreference = "Stop"
$backupScript = Join-Path (Split-Path -Parent $PSScriptRoot) "backup-staging-release.ps1"
. $backupScript
. (Join-Path (Split-Path -Parent $PSScriptRoot) "publish-root-config.ps1")
[void](Get-DesktopUpgradeMetadata)
Assert-MacDistributionSettings $SigningIdentity $NotaryKeychainProfile
if ([string]::IsNullOrWhiteSpace($RuntimeIdentifier)) {
	$machineArchitecture = (& uname -m).Trim()
	$RuntimeIdentifier = switch ($machineArchitecture) { "arm64" { "osx-arm64"; break } "x86_64" { "osx-x64"; break } default { throw "不支持的 macOS 处理器架构：$machineArchitecture" } }
}

function Read-SemanticVersion {
	param(
		[Parameter(Mandatory)][string]$Prompt,
		[string]$Value
	)

	do {
		if ([string]::IsNullOrWhiteSpace($Value)) { $Value = (Read-Host $Prompt).Trim() } else { $Value = $Value.Trim() }
		if ($Value -match '^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$') { return $Value }
		Write-Warning "版本号格式无效：$Value。请输入 Semantic Versioning 格式，例如 1.2.3。"
		$Value = $null
	} while ($true)
}

function Resolve-MacDeltaBaseline {
	param([string]$PatchDirectory, [string]$Version, [string]$InstallerPath)

	if (-not [string]::IsNullOrWhiteSpace($env:MAC_DELTA_BASE_DMG)) { return $env:MAC_DELTA_BASE_DMG }

	$pattern = "app_v*_to_v$Version.dmg"
	$previous = @(Get-ChildItem -LiteralPath $PatchDirectory -File -Filter $pattern)
	if ($previous.Count -eq 1) { return $previous[0].FullName }
	if ($previous.Count -gt 1) {
		Write-Warning "在 $PatchDirectory 找到多个 $Version 的基准 DMG，本次只生成全量升级包。请设置 MAC_DELTA_BASE_DMG 指向实际发布的文件。"
		return
	}

	# 首次发布可能只有安装包，按当前版本、渠道和架构精确匹配。
	if (Test-Path -LiteralPath $InstallerPath -PathType Leaf) { return $InstallerPath }
	Write-Warning "未找到 $Version 的已发布 DMG，本次只生成全量升级包。已检查 $(Join-Path $PatchDirectory $pattern) 和 $InstallerPath。也可设置 MAC_DELTA_BASE_DMG。"
}

$CurrentVersion = Read-SemanticVersion -Prompt "请输入当前版本号" -Value $CurrentVersion
$NextVersion = Read-SemanticVersion -Prompt "请输入下一版本号" -Value $NextVersion
[version]$currentVersionValue = $null
[version]$nextVersionValue = $null
if (-not [version]::TryParse($CurrentVersion, [ref]$currentVersionValue) -or -not [version]::TryParse($NextVersion, [ref]$nextVersionValue)) {
	throw "版本号格式无效。当前版本：$CurrentVersion；下一版本：$NextVersion"
}
if ($nextVersionValue -lt $currentVersionValue) { throw "下一版本号不能小于当前版本号。" }
$shouldGenerateUpgradePackage = $nextVersionValue -gt $currentVersionValue
if (-not $shouldGenerateUpgradePackage -and -not $InstallerOutputDirectory) { throw '生成 macOS 升级包时，目标版本必须高于当前版本。' }

$scriptsDirectory = Split-Path -Parent $PSScriptRoot
$repoRoot = if ([string]::IsNullOrWhiteSpace($SourceDirectory)) { Split-Path -Parent $scriptsDirectory } else { Split-Path -Parent ([System.IO.Path]::GetFullPath($SourceDirectory)) }
$RootDirectory = if ([string]::IsNullOrWhiteSpace($RootDirectory)) { Resolve-DesktopPublishRootDirectory -RuntimeIdentifier $RuntimeIdentifier -RepositoryRoot $repoRoot } else { $RootDirectory }
$stagingDirectory = Join-Path $RootDirectory "StagingRelease"
$dmgPrefix = 'WarrenqF1'
Assert-DesktopPublishRoot $RootDirectory $RuntimeIdentifier -Beta:$Beta
if ($Beta) {
	Assert-BetaSettings $stagingDirectory
	$BundleIdentifier = 'com.gildata.warrenqf1.beta'
	$dmgPrefix = 'WarrenqF1-beta'
}
$OssHost = Resolve-DesktopOssHost -RuntimeIdentifier $RuntimeIdentifier -OssHost $OssHost -Beta $Beta
$patchOutputDirectory = Join-Path $RootDirectory "OutputPatchPackage"
if ($shouldGenerateUpgradePackage) { Assert-DesktopUploadReady $RootDirectory $RuntimeIdentifier }
if (-not (Test-Path -LiteralPath $stagingDirectory -PathType Container)) { throw "未找到暂存发布目录：$stagingDirectory" }

$manifest = [ordered]@{
	mainAppName = "WarrenqF1.Desktop"
	clientVersion = $NextVersion
	appType = "OssClient"
	updateAppName = "WarrenqF1.Updater"
	updatePath = "update/"
}
if ($Beta) { $manifest.channel = 'beta' }
[System.IO.File]::WriteAllText((Join-Path $stagingDirectory "generalupdate.manifest.json"), ($manifest | ConvertTo-Json -Compress), [System.Text.UTF8Encoding]::new($false))

$packageScript = Join-Path $PSScriptRoot "package-mac.ps1"
$hasInstallerOutput = -not [string]::IsNullOrWhiteSpace($InstallerOutputDirectory)
# 全量升级需要已公证的 DMG。组合模式只制作一次，先在临时目录生成，上传后再输出安装包。
$directInstaller = $hasInstallerOutput -and -not $shouldGenerateUpgradePackage
$packageOutput = if ($directInstaller) { $InstallerOutputDirectory } else {
	Join-Path $RootDirectory (".mac-update-" + [guid]::NewGuid().ToString("N"))
}
try {
	if ($ResumeDmgNotarization) {
		& $packageScript -ResumeDmgNotarization $ResumeDmgNotarization -OutputDirectory $packageOutput
	} else {
		& $packageScript -RuntimeIdentifier $RuntimeIdentifier -RootDirectory $RootDirectory -PublishDirectory $stagingDirectory `
			-OutputDirectory $packageOutput -SigningIdentity $SigningIdentity -NotaryKeychainProfile $NotaryKeychainProfile -BundleIdentifier $BundleIdentifier -ArtifactEnvironment $ArtifactEnvironment -Beta:$Beta
	}
	if ($shouldGenerateUpgradePackage) {
		Write-Host '[阶段] 生成 macOS 升级包'
		$dmgFile = Join-Path $packageOutput "$dmgPrefix-$NextVersion-$RuntimeIdentifier.dmg"
		New-Item -ItemType Directory -Path $patchOutputDirectory -Force | Out-Null
		$packageName = "app_v${CurrentVersion}_to_v${NextVersion}.dmg"
		$finalPackage = Join-Path $patchOutputDirectory $packageName
		$tmpPackage = $finalPackage + ".$([guid]::NewGuid().ToString('N')).tmp"
		$feedPath = Join-Path $patchOutputDirectory "mac_app_update.json"
		$tmpFeed = $feedPath + ".$([guid]::NewGuid().ToString('N')).tmp"
		$deltaWork = $null
		try {
			Copy-Item -LiteralPath $dmgFile -Destination $tmpPackage
			$record = [ordered]@{
				PacketName = $packageName
				Hash = (Get-FileHash -LiteralPath $tmpPackage -Algorithm SHA256).Hash.ToLowerInvariant()
				Version = $NextVersion
				Url = $OssHost.TrimEnd('/') + '/' + [Uri]::EscapeDataString($packageName)
				PubTime = [DateTimeOffset]::UtcNow.ToString('O')
			}
			$deltaTool = Resolve-MacBinaryDeltaTool
			if ($deltaTool) {
				$installerDmg = Join-Path $RootDirectory "output/$dmgPrefix-$CurrentVersion-$RuntimeIdentifier.dmg"
				$baselineDmg = Resolve-MacDeltaBaseline $patchOutputDirectory $CurrentVersion $installerDmg
				if ($baselineDmg) {
					Write-Host "macOS 差分基准 DMG：$baselineDmg"
					$deltaWork = Join-Path $patchOutputDirectory (".mac-delta-" + [guid]::NewGuid().ToString("N"))
					try {
						. (Join-Path $PSScriptRoot 'mac-bundle-delta.ps1')
						$deltaImage = New-MacBundleDelta -Tool $deltaTool -BaselineDmg $baselineDmg -TargetDmg $dmgFile `
							-WorkDirectory $deltaWork -Identity $SigningIdentity -BundleIdentifier $BundleIdentifier `
							-CurrentVersion $CurrentVersion -NextVersion $NextVersion
						if ((Get-Item -LiteralPath $deltaImage).Length -lt (Get-Item -LiteralPath $dmgFile).Length) {
							$deltaHash = (Get-FileHash -LiteralPath $deltaImage -Algorithm SHA256).Hash.ToLowerInvariant()
							$deltaName = "delta_v$($CurrentVersion)_to_v$NextVersion-$deltaHash.delta.dmg"
							[IO.File]::Move($deltaImage, (Join-Path $patchOutputDirectory $deltaName), $true)
							$record.Delta = [ordered]@{
								FromVersion = $CurrentVersion
								Hash = $deltaHash
								Url = $OssHost.TrimEnd('/') + '/' + [Uri]::EscapeDataString($deltaName)
							}
							Write-Host "macOS 差分升级包已生成：$deltaName"
						}
						else { Write-Host '差分包没有节省下载体积，本次提供全量升级。' }
					}
					catch { Write-Warning "生成 macOS 差分包失败，本次提供全量升级。$($_.Exception.Message)" }
				}
			}
			else {
				Write-Warning '未找到 BinaryDelta，本次只生成全量升级包。请在 ~/Library/Application Support/WarrenqF1/Sparkle 放置官方发行包内容，或设置 MAC_BINARY_DELTA_TOOL。'
			}
			Write-MergedDesktopUpgradeFeed -ExistingPath $feedPath -NewJson (ConvertTo-Json -InputObject $record -Compress) `
				-OutputPath $tmpFeed -RecordKey "Version"
			Publish-DesktopUpgradePackage -PreparedPackage $tmpPackage -PackagePath $finalPackage `
				-PreparedFeed $tmpFeed -FeedPath $feedPath
		}
		finally {
			foreach ($tempFile in $tmpPackage, $tmpFeed) {
				if (Test-Path -LiteralPath $tempFile) { Remove-Item -LiteralPath $tempFile -Force }
			}
			if ($deltaWork -and (Test-Path -LiteralPath $deltaWork) -and
				(Resolve-Path -LiteralPath $deltaWork).Path -ceq [IO.Path]::GetFullPath($deltaWork)) {
				Remove-Item -LiteralPath $deltaWork -Recurse -Force
			}
		}
		Write-Host "macOS 完整升级映像和更新清单生成完成：$patchOutputDirectory"
	}
}
finally {
	if (-not $directInstaller -and (Test-Path -LiteralPath $packageOutput)) {
		Remove-Item -LiteralPath $packageOutput -Recurse -Force
	}
}
if ($BackupStagingRelease) { Backup-StagingRelease -StagingDirectory $stagingDirectory -Version $NextVersion }
if ($shouldGenerateUpgradePackage) {
	$installer = if ($hasInstallerOutput) { @{ OutputDirectory = [IO.Path]::GetFullPath($InstallerOutputDirectory) } }
	Publish-DesktopArchive $RootDirectory $RuntimeIdentifier $CurrentVersion $NextVersion $DeferredUpload $installer -Beta:$Beta
}
