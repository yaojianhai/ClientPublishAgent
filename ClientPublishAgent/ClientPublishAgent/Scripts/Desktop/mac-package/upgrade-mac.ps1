param(
	[ValidateSet("osx-arm64", "osx-x64")]
	[string]$RuntimeIdentifier,
	[string]$CurrentVersion,
	[string]$NextVersion,
	[string]$OssHost,
	[string]$RootDirectory,
	[string]$SourceDirectory = $env:CLIENT_PUBLISH_SOURCE_DIRECTORY,
	[bool]$BackupStagingRelease = $true,
	[string]$SigningIdentity = $env:APPLE_SIGNING_IDENTITY,
	[string]$NotaryKeychainProfile = $env:APPLE_NOTARY_PROFILE,
	[string]$BundleIdentifier = "com.gildata.warrenqf1",
	[string]$InstallerOutputDirectory,
	[string]$ResumeDmgNotarization
)

$ErrorActionPreference = "Stop"
$backupScript = Join-Path (Split-Path -Parent $PSScriptRoot) "backup-staging-release.ps1"
. $backupScript
. (Join-Path (Split-Path -Parent $PSScriptRoot) "publish-root-config.ps1")
$machineArchitecture = (& uname -m).Trim()
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($machineArchitecture)) {
	throw "无法获取当前系统处理器架构。"
}
if ([string]::IsNullOrWhiteSpace($RuntimeIdentifier)) {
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

$CurrentVersion = Read-SemanticVersion -Prompt "请输入当前版本号" -Value $CurrentVersion
$NextVersion = Read-SemanticVersion -Prompt "请输入下一版本号" -Value $NextVersion
[version]$currentVersionValue = $null
[version]$nextVersionValue = $null
if (-not [version]::TryParse($CurrentVersion, [ref]$currentVersionValue) -or -not [version]::TryParse($NextVersion, [ref]$nextVersionValue)) {
	throw "版本号格式无效。当前版本：$CurrentVersion；下一版本：$NextVersion"
}
if ($nextVersionValue -lt $currentVersionValue) { throw "下一版本号不能小于当前版本号。" }
$shouldGenerateUpgradePackage = $nextVersionValue -gt $currentVersionValue

$scriptsDirectory = Split-Path -Parent $PSScriptRoot
$repoRoot = if ([string]::IsNullOrWhiteSpace($SourceDirectory)) { Split-Path -Parent $scriptsDirectory } else { Split-Path -Parent ([System.IO.Path]::GetFullPath($SourceDirectory)) }
$RootDirectory = if ([string]::IsNullOrWhiteSpace($RootDirectory)) { Resolve-DesktopPublishRootDirectory -RuntimeIdentifier $RuntimeIdentifier -RepositoryRoot $repoRoot } else { $RootDirectory }
$OssHost = Resolve-DesktopOssHost -RuntimeIdentifier $RuntimeIdentifier -OssHost $OssHost
$stagingDirectory = Join-Path $RootDirectory "StagingRelease"
$oldDirectory = Join-Path $RootDirectory "OldRelease"
$patchOutputDirectory = Join-Path $RootDirectory "OutputPatchPackage"
$toolArchitectureDirectory = switch ($machineArchitecture) {
	"arm64" { "arm64"; break }
	"x86_64" { "x64"; break }
	default { throw "不支持的 macOS 处理器架构：$machineArchitecture" }
}
$patchTool = Join-Path $PSScriptRoot "$toolArchitectureDirectory/GeneralUpdate.Tools.Cmd"
if (-not (Test-Path -LiteralPath $stagingDirectory -PathType Container)) { throw "未找到暂存发布目录：$stagingDirectory" }

$manifest = [ordered]@{
	mainAppName = "WarrenqF1.Desktop"
	clientVersion = $NextVersion
	appType = "OssClient"
	updateAppName = "WarrenqF1.Updater"
	updatePath = "update/"
}
[System.IO.File]::WriteAllText((Join-Path $stagingDirectory "generalupdate.manifest.json"), ($manifest | ConvertTo-Json -Compress), [System.Text.UTF8Encoding]::new($false))

if ([string]::IsNullOrWhiteSpace($SigningIdentity) -ne [string]::IsNullOrWhiteSpace($NotaryKeychainProfile)) {
	throw "macOS 自动更新要求同时提供 Developer ID 签名身份和 notarytool 钥匙串配置名称。"
}
if (-not [string]::IsNullOrWhiteSpace($SigningIdentity)) {
	if ($shouldGenerateUpgradePackage -or $InstallerOutputDirectory) {
		$packageScript = Join-Path $PSScriptRoot "package-mac.ps1"
		$hasInstallerOutput = -not [string]::IsNullOrWhiteSpace($InstallerOutputDirectory)
		$packageOutput = if ($hasInstallerOutput) { $InstallerOutputDirectory } else {
			Join-Path $RootDirectory (".mac-update-" + [guid]::NewGuid().ToString("N"))
		}
		try {
			if ($ResumeDmgNotarization) {
				& $packageScript -ResumeDmgNotarization $ResumeDmgNotarization -OutputDirectory $packageOutput
			} else {
				& $packageScript -RuntimeIdentifier $RuntimeIdentifier -RootDirectory $RootDirectory -PublishDirectory $stagingDirectory `
					-OutputDirectory $packageOutput -SigningIdentity $SigningIdentity -NotaryKeychainProfile $NotaryKeychainProfile -BundleIdentifier $BundleIdentifier
			}
			if ($shouldGenerateUpgradePackage) {
				Write-Host '[阶段] 生成 macOS 升级包'
				$dmgFile = Join-Path $packageOutput "WarrenqF1-$NextVersion-$RuntimeIdentifier.dmg"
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
						$baselineDmg = $env:MAC_DELTA_BASE_DMG
						if ([string]::IsNullOrWhiteSpace($baselineDmg)) {
							$previous = @(Get-ChildItem -LiteralPath $patchOutputDirectory -File -Filter "app_v*_to_v$CurrentVersion.dmg")
							if ($previous.Count -eq 1) { $baselineDmg = $previous[0].FullName }
							elseif ($previous.Count -gt 1) {
								Write-Warning "找到多个 $CurrentVersion 的基准 DMG，请设置 MAC_DELTA_BASE_DMG 指向实际发布的文件。"
							}
						}
						if ([string]::IsNullOrWhiteSpace($baselineDmg)) {
							Write-Warning "无法确定 $CurrentVersion 的已发布 DMG，本次只生成全量升级包。查找目录：$patchOutputDirectory。也可设置 MAC_DELTA_BASE_DMG。"
						}
						else {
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
			if (-not $hasInstallerOutput -and (Test-Path -LiteralPath $packageOutput)) {
				Remove-Item -LiteralPath $packageOutput -Recurse -Force
			}
		}
	}
	if ($BackupStagingRelease) { Backup-StagingRelease -StagingDirectory $stagingDirectory -Version $NextVersion }
	return
}

function Save-OldRelease {
	param(
		[Parameter(Mandatory)][string]$SourceDirectory,
		[Parameter(Mandatory)][string]$DestinationDirectory
	)

	$destinationParent = Split-Path -Parent $DestinationDirectory
	if (Test-Path -LiteralPath $DestinationDirectory) {
		if (-not (Test-Path -LiteralPath $DestinationDirectory -PathType Container)) { throw "旧版本路径不是目录：$DestinationDirectory" }
		Remove-Item -LiteralPath $DestinationDirectory -Recurse -Force
	}
	New-Item -ItemType Directory -Path $destinationParent -Force | Out-Null
	Copy-Item -LiteralPath $SourceDirectory -Destination $DestinationDirectory -Recurse -Force
}

if (-not $shouldGenerateUpgradePackage) {
	Write-Host "下一版本号不大于当前版本号，跳过升级包生成。"
	Save-OldRelease -SourceDirectory $stagingDirectory -DestinationDirectory $oldDirectory
	Write-Host "已将最新暂存发布保存为 OldRelease：$oldDirectory"
	if ($BackupStagingRelease) { Backup-StagingRelease -StagingDirectory $stagingDirectory -Version $NextVersion }
	return
}

$oldReleaseHasContent = Test-Path -LiteralPath $oldDirectory -PathType Container
if ($oldReleaseHasContent) { $oldReleaseHasContent = @(Get-ChildItem -LiteralPath $oldDirectory -Force).Count -gt 0 }
if ($oldReleaseHasContent) {
	if (-not (Test-Path -LiteralPath $patchTool -PathType Leaf)) { throw "未找到 macOS 差分工具：$patchTool" }
	$architectures = (& lipo -archs $patchTool).Trim().Split(" ", [System.StringSplitOptions]::RemoveEmptyEntries)
	if ($LASTEXITCODE -ne 0 -or $architectures -notcontains $machineArchitecture) { throw "差分工具不支持当前系统处理器架构 $machineArchitecture：$patchTool（当前：$($architectures -join ', ')）" }
	& chmod +x $patchTool
	if ($LASTEXITCODE -ne 0) { throw "无法设置 macOS 差分工具执行权限：$patchTool" }
	Write-Host '[阶段] 生成差分包'
	Invoke-DesktopDeltaPackage -Tool $patchTool -OldDirectory $oldDirectory -StagingDirectory $stagingDirectory `
		-OutputDirectory $patchOutputDirectory -OssHost $OssHost -CurrentVersion $CurrentVersion -NextVersion $NextVersion
} else { Write-Host "OldRelease 不存在或为空，首次发布跳过差分包生成。" }

Save-OldRelease -SourceDirectory $stagingDirectory -DestinationDirectory $oldDirectory
Write-Host "macOS 升级包处理完成：$oldDirectory"
if ($BackupStagingRelease) { Backup-StagingRelease -StagingDirectory $stagingDirectory -Version $NextVersion }
