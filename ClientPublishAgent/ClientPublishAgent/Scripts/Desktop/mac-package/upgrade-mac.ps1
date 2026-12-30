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

# 旧版升级器会用已安装应用的签名要求校验新应用，仅检查公证结果不能证明两版可互相覆盖。
function Assert-MacProductionUpgrade {
	param([string]$Image, [string]$BaselineImage, [string]$From, [string]$To, [string]$Runtime, [string]$Bundle)
	$PSNativeCommandUseErrorActionPreference = $false
	$architecture = if ($Runtime -eq 'osx-arm64') { 'arm64' } else { 'x86_64' }
	$mounts = [Collections.Generic.List[string]]::new()
	$work = [IO.Directory]::CreateTempSubdirectory('warrenq-verify-').FullName
	function Read-MountedMacApplication([string]$Dmg, [string]$Label) {
		$mount = [IO.Directory]::CreateDirectory((Join-Path $work $Label)).FullName
		& hdiutil attach -readonly -nobrowse -noautoopen -mountpoint $mount $Dmg | Out-Host
		if ($LASTEXITCODE -ne 0) { throw "无法挂载待校验映像：$Dmg" }
		$mounts.Add($mount)
		$apps = @(Get-ChildItem -LiteralPath $mount -Directory -Filter '*.app')
		if ($apps.Count -ne 1 -or $apps[0].LinkTarget) { throw "映像中没有唯一的应用：$Dmg" }
		return $apps[0].FullName
	}
	function Read-MacUpgradeManifest([string]$App) {
		return [IO.File]::ReadAllText((Join-Path $App 'Contents/MacOS/generalupdate.manifest.json')) | ConvertFrom-Json
	}
	try {
		$newApp = Read-MountedMacApplication $Image 'target'
		$install = Join-Path $newApp 'Contents/MacOS'
		$manifest = Read-MacUpgradeManifest $newApp
		Assert-DesktopReleaseChannel $install
		if ($manifest.clientVersion -cne $To -or $manifest.mainAppName -cne 'WarrenqF1.Desktop' -or
			$manifest.updateAppName -cne 'WarrenqF1.Updater' -or $manifest.updatePath -cnotin 'update/', 'update') {
			throw '正式版 DMG 内的版本、主程序或升级器路径不符。'
		}
		$settings = [IO.File]::ReadAllText((Join-Path $install 'update-settings.json')) | ConvertFrom-Json
		if ($settings.Enabled -isnot [bool] -or !$settings.Enabled -or $settings.AutoInstall -isnot [bool] -or
			!$settings.AutoInstall -or !$settings.AppSecretKey) { throw '正式版 DMG 中自动升级配置无效或已禁用。' }
		foreach ($name in 'WarrenqF1.Desktop','update/WarrenqF1.Updater') {
			$file = Get-Item -LiteralPath (Join-Path $install $name) -Force -ErrorAction Stop
			if ($file.LinkTarget -or !([IO.File]::GetUnixFileMode($file.FullName) -band [IO.UnixFileMode]::UserExecute)) { throw "程序不可执行：$name" }
			$arches = & lipo -archs $file.FullName
			if ($LASTEXITCODE -ne 0 -or ($arches -split '\s+') -cnotcontains $architecture) { throw "程序不支持目标架构 $architecture：$name" }
		}
		& codesign --verify --deep --strict $newApp
		if ($LASTEXITCODE -ne 0) { throw '正式版应用内嵌签名校验失败。' }
		& codesign --verify --strict -R "=anchor apple generic and identifier `"$Bundle`"" $newApp
		if ($LASTEXITCODE -ne 0) { throw '正式版应用签名或 Bundle ID 校验失败。' }
		$oldApp = $null
		if ($BaselineImage) {
			$oldApp = Read-MountedMacApplication $BaselineImage 'baseline'
		} else {
			$installed = '/Applications/Warrenq F1.app'
			if ([IO.File]::Exists((Join-Path $installed 'Contents/MacOS/generalupdate.manifest.json')) -and
				(Read-MacUpgradeManifest $installed).clientVersion -ceq $From) { $oldApp = $installed }
		}
		if (!$oldApp) {
			Write-Warning "未找到正式版 $From 的原始应用，本次无法核对原签名。发布前请用原版实测，或将 MAC_DELTA_BASE_DMG 指向原安装 DMG 后再打包。"
			return
		}
		if ((Read-MacUpgradeManifest $oldApp).clientVersion -cne $From) { throw "原版 DMG 版本与 $From 不符。" }
		$display = & codesign -d --verbose=4 -r- $oldApp 2>&1
		$code = $display -join [Environment]::NewLine
		$team = [regex]::Match($code, '(?m)^TeamIdentifier=([A-Za-z0-9]{10})\r?$').Groups[1].Value
		$requirement = [regex]::Match($code, '(?m)^designated => (.+)$').Groups[1].Value.Trim()
		if ($LASTEXITCODE -ne 0 -or !$team -or !$requirement) { throw '无法读取旧正式版的签名要求。' }
		$developer = "anchor apple generic and certificate leaf[subject.OU] = `"$team`" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
		& codesign --verify --strict -R "=$developer" $Image
		if ($LASTEXITCODE -ne 0) { throw '新 DMG 与旧正式版的 Developer ID 团队不一致。' }
		& codesign --verify --strict -R "=$requirement" $newApp
		if ($LASTEXITCODE -ne 0) { throw '新应用不符合已发正式版的签名要求，旧客户端会拒绝升级。' }
		Write-Host "已核对正式版 $Runtime $From 到 $To 的升级签名。"
	}
	finally {
		foreach ($mount in $mounts) {
			for ($i = 0; $i -lt 3; $i++) {
				& hdiutil detach $mount | Out-Host
				if ($LASTEXITCODE -eq 0) { break }
				if ($i -lt 2) { Start-Sleep -Milliseconds 500 }
			}
			if ($LASTEXITCODE -ne 0) { Write-Warning "请手动卸载映像：$mount" }
		}
		# 只删除空目录，绝不递归删除挂载点。
		foreach ($dir in @((Join-Path $work 'baseline'), (Join-Path $work 'target'), $work)) {
			try { if ([IO.Directory]::Exists($dir)) { [IO.Directory]::Delete($dir) } }
			catch [IO.IOException] { Write-Warning "暂未清理校验目录：$dir" }
		}
	}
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
if (!$Beta -and $shouldGenerateUpgradePackage -and $CurrentVersion -ceq '1.0.0' -and !(Get-DesktopUpgradeMetadata).IsMandatory) {
	throw '正式 Mac 从已发的 1.0.0 首次升级时，请选择强制升级。'
}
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
			$installerDmg = Join-Path $RootDirectory "output/$dmgPrefix-$CurrentVersion-$RuntimeIdentifier.dmg"
			$baselineDmg = Resolve-MacDeltaBaseline $patchOutputDirectory $CurrentVersion $installerDmg
			if (!$Beta) {
				Assert-MacProductionUpgrade -Image $dmgFile -BaselineImage $baselineDmg -From $CurrentVersion -To $NextVersion -Runtime $RuntimeIdentifier -Bundle $BundleIdentifier
			}
			if ($deltaTool) {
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
