$ErrorActionPreference = 'Stop'
$desktop = Join-Path (Split-Path -Parent $PSScriptRoot) 'ClientPublishAgent/Scripts/Desktop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('mac-bundle-upgrade-' + [guid]::NewGuid().ToString('N'))
$mac = Join-Path $root 'mac-package'
$staging = Join-Path $root 'StagingRelease'
$updates = Join-Path $root 'OutputPatchPackage'
$oldDeltaTool = $env:MAC_BINARY_DELTA_TOOL
$oldBaseline = $env:MAC_DELTA_BASE_DMG
New-Item -ItemType Directory -Path $mac, $staging, $updates | Out-Null
$previousUpgradeType = $env:CLIENT_PUBLISH_UPGRADE_TYPE
$previousDescription = $env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION
try {
	$env:CLIENT_PUBLISH_UPGRADE_TYPE = 'optional'
	$env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION = "批量上传研报`n支持对比多家公司"
	$env:MAC_BINARY_DELTA_TOOL = $null
	$env:MAC_DELTA_BASE_DMG = $null
	Copy-Item -LiteralPath (Join-Path $desktop 'mac-package/upgrade-mac.ps1') -Destination $mac
	Copy-Item -LiteralPath (Join-Path $desktop 'publish-root-config.ps1') -Destination $root
	Set-Content -LiteralPath (Join-Path $root 'publish-upgrade-archive.ps1') -Value 'param($RuntimeIdentifier) if ($RuntimeIdentifier -ne "osx-arm64") { throw "Expected Mac archive" }'
	Set-Content -LiteralPath (Join-Path $root 'backup-staging-release.ps1') -Value 'function Backup-StagingRelease {}'
	Set-Content -LiteralPath (Join-Path $updates 'oss_config.json') -Value 'legacy feed'
	Set-Content -LiteralPath (Join-Path $mac 'package-mac.ps1') -Value @'
param($RuntimeIdentifier,$RootDirectory,$PublishDirectory,$OutputDirectory,$SigningIdentity,$NotaryKeychainProfile,$BundleIdentifier,[switch]$Beta)
if ($SigningIdentity -ne 'test identity' -or $NotaryKeychainProfile -ne 'test profile') { throw 'Missing signing settings.' }
if (Test-Path -LiteralPath (Join-Path $RootDirectory 'fail')) { throw 'Simulated notarization failure.' }
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$version = (Get-Content -LiteralPath (Join-Path $PublishDirectory 'generalupdate.manifest.json') -Raw | ConvertFrom-Json).clientVersion
$prefix = if ($Beta) { 'WarrenqF1-beta' } else { 'WarrenqF1' }
Set-Content -LiteralPath (Join-Path $OutputDirectory "$prefix-$version-$RuntimeIdentifier.dmg") -Value ("signed $version " * 10)
'@
	function uname { $global:LASTEXITCODE = 0; return 'arm64' }
	$params = @{
		RuntimeIdentifier = 'osx-arm64'; RootDirectory = $root; CurrentVersion = '1.0.0'; NextVersion = '1.0.1'
		OssHost = 'https://example.test/osx-arm64'; SigningIdentity = 'test identity'; NotaryKeychainProfile = 'test profile'
		BackupStagingRelease = $false
	}
	# 测试映像是文本，模拟 Mac 挂载与签名检查，保留升级入口的版本和升级类型判断。
	$upgradeScript = Join-Path $mac 'upgrade-mac.ps1'
	$mock = 'function Assert-MacProductionUpgrade($Image,$BaselineImage,$From,$To,$Runtime,$Bundle) { if (![IO.File]::Exists($Image) -or $Bundle -cne "com.gildata.warrenqf1") { throw "无效的正式版测试映像。" } }'
	$fixture = [IO.File]::ReadAllText($upgradeScript).Replace('function Resolve-MacDeltaBaseline {', $mock + "`nfunction Resolve-MacDeltaBaseline {")
	[IO.File]::WriteAllText($upgradeScript,$fixture,[Text.UTF8Encoding]::new($true))
	$invalid = $params.Clone()
	$invalid.SigningIdentity = $invalid.NotaryKeychainProfile = ''
	try { & (Join-Path $mac 'upgrade-mac.ps1') @invalid; throw 'Missing signing configuration accepted' }
	catch { if ($_.Exception.Message -notlike '*Developer ID Application*notarytool*') { throw } }
	if (Test-Path (Join-Path $staging 'generalupdate.manifest.json')) { throw 'Invalid release modified staging' }
	try { & $upgradeScript @params; throw '首次升级允许了可选类型。' }
	catch { if ($_.Exception.Message -notlike '*首次升级*强制升级*') { throw } }
	$env:CLIENT_PUBLISH_UPGRADE_TYPE = 'mandatory'
	& $upgradeScript @params
	$feed = Join-Path $updates 'mac_app_update.json'
	$first = Get-Content -LiteralPath $feed -Raw | ConvertFrom-Json -NoEnumerate
	if ($first -isnot [array] -or $first.Count -ne 1) { throw 'First update must be a JSON array.' }
	$record = $first[0]
	if ($record.IsMandatory -isnot [bool] -or !$record.IsMandatory -or
		$record.Description -cne $env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION) { throw 'macOS 升级类型或简介不正确。' }
	$payload = Join-Path $updates 'app_v1.0.0_to_v1.0.1.dmg'
	if ($record.Url -ne 'https://example.test/osx-arm64/app_v1.0.0_to_v1.0.1.dmg' -or $record.Version -ne '1.0.1' -or
		$record.Hash -ne (Get-FileHash -LiteralPath $payload).Hash) { throw 'Unexpected update manifest.' }
	if ((Get-Content -LiteralPath (Join-Path $updates 'oss_config.json')).Trim() -ne 'legacy feed') { throw 'Legacy update feed was overwritten.' }
	$params.CurrentVersion = '1.0.1'
	$params.NextVersion = '1.0.2'
	$env:MAC_BINARY_DELTA_TOOL = 'fixture-binary-delta'
	$deltaCall = @{}
	Set-Content -LiteralPath (Join-Path $mac 'mac-bundle-delta.ps1') -Value @'
function New-MacBundleDelta {
	param($Tool,$BaselineDmg,$TargetDmg,$WorkDirectory,$Identity,$BundleIdentifier,$CurrentVersion,$NextVersion)
	$deltaCall.Baseline = $BaselineDmg
	if ($Tool -cne 'fixture-binary-delta') { throw 'Unexpected delta tool.' }
	[void][IO.Directory]::CreateDirectory($WorkDirectory)
	$image = Join-Path $WorkDirectory 'bundle.delta.dmg'
	[IO.File]::WriteAllText($image, 'delta')
	return $image
}
'@
	& (Join-Path $mac 'upgrade-mac.ps1') @params
	& (Join-Path $mac 'upgrade-mac.ps1') @params
	if ($deltaCall.Baseline -cne $payload) { throw 'Expected the previously released signed DMG as baseline.' }
	$original = Get-Content -LiteralPath $feed -Raw
	$history = $original | ConvertFrom-Json -NoEnumerate
	if ($history.Count -ne 2 -or ($history.Version -join ',') -cne '1.0.1,1.0.2' -or
		$history[0].Hash -ne $record.Hash -or -not (Test-Path -LiteralPath $payload -PathType Leaf)) {
		throw 'macOS update history was lost, reordered, or duplicated.'
	}
	$delta = $history[1].Delta
	$deltaFile = Join-Path $updates ([IO.Path]::GetFileName(([Uri]$delta.Url).AbsolutePath))
	if ($delta.FromVersion -cne '1.0.1' -or $delta.Hash -ne (Get-FileHash -LiteralPath $deltaFile).Hash -or
		$history[1].Url -cne 'https://example.test/osx-arm64/app_v1.0.1_to_v1.0.2.dmg') {
		throw 'Missing verified delta metadata or compatible full fallback.'
	}

	function Assert-DeltaBaseline($releaseRoot, $expected, [switch]$Beta) {
		$deltaCall.Clear()
		$runtime = Split-Path -Leaf $releaseRoot
		$upload = $null
		& (Join-Path $mac 'upgrade-mac.ps1') @params -Beta:$Beta -RootDirectory $releaseRoot -CurrentVersion '1.0.0' -NextVersion '1.0.1' `
			-RuntimeIdentifier $runtime -OssHost "https://example.test/$runtime" -DeferredUpload ([ref]$upload)
		$entry = Get-Content -LiteralPath "$releaseRoot/OutputPatchPackage/mac_app_update.json" -Raw | ConvertFrom-Json
		if ($deltaCall.Baseline -cne $expected -or [bool]$entry.Delta -ne [bool]$expected) {
			throw "Unexpected delta baseline: '$($deltaCall.Baseline)', expected '$expected'."
		}
	}
	$betaSettings = '{"Channel":"beta","Enabled":true,"AutoInstall":true,"AppSecretKey":"fixture"}'
	foreach ($case in @(
		@{ Root = 'publish/osx-x64'; File = 'WarrenqF1-1.0.0-osx-x64.dmg'; Beta = $false }
		@{ Root = 'publish-Beta/osx-x64'; File = 'WarrenqF1-beta-1.0.0-osx-x64.dmg'; Beta = $true }
	)) {
		$releaseRoot = Join-Path $root $case.Root
		New-Item -ItemType Directory -Path "$releaseRoot/output", "$releaseRoot/StagingRelease" -Force | Out-Null
		if ($case.Beta) { Set-Content -LiteralPath "$releaseRoot/StagingRelease/update-settings.json" -Value $betaSettings }
		$installer = Join-Path $releaseRoot "output/$($case.File)"
		Set-Content -LiteralPath $installer -Value 'first x64 installer'
		Assert-DeltaBaseline $releaseRoot $installer -Beta:$case.Beta
	}

	$betaRoot = Join-Path $root 'publish-Beta/osx-arm64'
	$betaOutput = Join-Path $betaRoot 'output'
	$betaUpdates = Join-Path $betaRoot 'OutputPatchPackage'
	New-Item -ItemType Directory -Path $betaOutput, "$betaRoot/StagingRelease" -Force | Out-Null
	Set-Content -LiteralPath "$betaRoot/StagingRelease/update-settings.json" -Value $betaSettings
	foreach ($other in 'WarrenqF1-1.0.0-osx-arm64.dmg', 'WarrenqF1-beta-1.0.0-osx-x64.dmg', 'WarrenqF1-beta-0.9.9-osx-arm64.dmg') {
		Set-Content -LiteralPath (Join-Path $betaOutput $other) -Value 'wrong channel, runtime or version'
	}
	Assert-DeltaBaseline $betaRoot $null -Beta
	$installer = Join-Path $betaOutput 'WarrenqF1-beta-1.0.0-osx-arm64.dmg'
	Set-Content -LiteralPath $installer -Value 'first beta installer'
	Assert-DeltaBaseline $betaRoot $installer -Beta
	$previous = Join-Path $betaUpdates 'app_v0.9.9_to_v1.0.0.dmg'
	Set-Content -LiteralPath $previous -Value 'previous update'
	Assert-DeltaBaseline $betaRoot $previous -Beta
	$env:MAC_DELTA_BASE_DMG = Join-Path $betaRoot 'explicit.dmg'
	Set-Content -LiteralPath $env:MAC_DELTA_BASE_DMG -Value 'explicit baseline'
	Assert-DeltaBaseline $betaRoot $env:MAC_DELTA_BASE_DMG -Beta
	$env:MAC_DELTA_BASE_DMG = $null
	Set-Content -LiteralPath "$betaUpdates/app_v0.9.8_to_v1.0.0.dmg" -Value 'another update'
	Assert-DeltaBaseline $betaRoot $null -Beta

	Set-Content -LiteralPath (Join-Path $root 'fail') -Value ''
	$params.CurrentVersion = '1.0.2'
	$params.NextVersion = '1.0.3'
	try {
		& (Join-Path $mac 'upgrade-mac.ps1') @params
		throw 'Expected packaging to fail.'
	}
	catch { if ($_.Exception.Message -ne 'Simulated notarization failure.') { throw } }
	if ((Get-Content -LiteralPath $feed -Raw) -cne $original -or
		(Test-Path -LiteralPath (Join-Path $updates 'app_v1.0.2_to_v1.0.3.dmg'))) { throw 'Unverified release changed the update feed.' }
	Remove-Item -LiteralPath (Join-Path $root 'fail')
	$env:MAC_BINARY_DELTA_TOOL = $null
	[IO.File]::WriteAllText($feed, '[{"Version":')
	try {
		& (Join-Path $mac 'upgrade-mac.ps1') @params
		throw 'Expected invalid history to fail.'
	}
	catch { if ($_.Exception.Message -notlike '升级清单 JSON 无效*') { throw } }
	if ([IO.File]::ReadAllText($feed) -cne '[{"Version":' -or
		(Test-Path -LiteralPath (Join-Path $updates 'app_v1.0.2_to_v1.0.3.dmg'))) { throw 'Invalid history was overwritten.' }
	[IO.File]::WriteAllText($feed, $original)
	$env:MAC_BINARY_DELTA_TOOL = 'fixture-binary-delta'
	Set-Content -LiteralPath (Join-Path $mac 'mac-bundle-delta.ps1') -Value 'function New-MacBundleDelta { throw "Simulated patch validation failure." }'
	& (Join-Path $mac 'upgrade-mac.ps1') @params
	$latest = ([IO.File]::ReadAllText($feed) | ConvertFrom-Json -NoEnumerate)[-1]
	if ($latest.Version -cne '1.0.3' -or $latest.Delta -or
		-not (Test-Path -LiteralPath (Join-Path $updates 'app_v1.0.2_to_v1.0.3.dmg'))) { throw 'Patch failure blocked full update fallback.' }
	Write-Host 'macOS complete bundle upgrade checks passed.'
}
finally {
	$env:CLIENT_PUBLISH_UPGRADE_TYPE = $previousUpgradeType
	$env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION = $previousDescription
	$env:MAC_BINARY_DELTA_TOOL = $oldDeltaTool
	$env:MAC_DELTA_BASE_DMG = $oldBaseline
	if ((Resolve-Path -LiteralPath $root).Path -eq $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
