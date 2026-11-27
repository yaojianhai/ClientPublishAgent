$ErrorActionPreference = 'Stop'
$desktop = Join-Path (Split-Path -Parent $PSScriptRoot) 'ClientPublishAgent/Scripts/Desktop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('mac-bundle-upgrade-' + [guid]::NewGuid().ToString('N'))
$mac = Join-Path $root 'mac-package'
$staging = Join-Path $root 'StagingRelease'
$updates = Join-Path $root 'OutputPatchPackage'
New-Item -ItemType Directory -Path $mac, $staging, $updates | Out-Null
try {
	Copy-Item -LiteralPath (Join-Path $desktop 'mac-package/upgrade-mac.ps1') -Destination $mac
	Copy-Item -LiteralPath (Join-Path $desktop 'publish-root-config.ps1') -Destination $root
	Set-Content -LiteralPath (Join-Path $root 'backup-staging-release.ps1') -Value 'function Backup-StagingRelease {}'
	Set-Content -LiteralPath (Join-Path $updates 'oss_config.json') -Value 'legacy feed'
	Set-Content -LiteralPath (Join-Path $mac 'package-mac.ps1') -Value @'
param($RuntimeIdentifier,$RootDirectory,$PublishDirectory,$OutputDirectory,$SigningIdentity,$NotaryKeychainProfile,$BundleIdentifier)
if ($SigningIdentity -ne 'test identity' -or $NotaryKeychainProfile -ne 'test profile') { throw 'Missing signing settings.' }
if (Test-Path -LiteralPath (Join-Path $RootDirectory 'fail')) { throw 'Simulated notarization failure.' }
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$version = (Get-Content -LiteralPath (Join-Path $PublishDirectory 'generalupdate.manifest.json') -Raw | ConvertFrom-Json).clientVersion
Set-Content -LiteralPath (Join-Path $OutputDirectory "WarrenqF1-$version-$RuntimeIdentifier.dmg") -Value "signed $version"
'@
	function uname { $global:LASTEXITCODE = 0; return 'arm64' }
	$params = @{
		RuntimeIdentifier = 'osx-arm64'; RootDirectory = $root; CurrentVersion = '1.0.0'; NextVersion = '1.0.1'
		OssHost = 'https://example.test/osx-arm64'; SigningIdentity = 'test identity'; NotaryKeychainProfile = 'test profile'
		BackupStagingRelease = $false
	}
	& (Join-Path $mac 'upgrade-mac.ps1') @params
	$feed = Join-Path $updates 'mac_app_update.json'
	$original = Get-Content -LiteralPath $feed -Raw
	$record = $original | ConvertFrom-Json
	$payload = Join-Path $updates 'app_v1.0.0_to_v1.0.1.dmg'
	if ($record.Url -ne 'https://example.test/osx-arm64/app_v1.0.0_to_v1.0.1.dmg' -or $record.Version -ne '1.0.1' -or
		$record.Hash -ne (Get-FileHash -LiteralPath $payload).Hash) { throw 'Unexpected update manifest.' }
	if ((Get-Content -LiteralPath (Join-Path $updates 'oss_config.json')).Trim() -ne 'legacy feed') { throw 'Legacy update feed was overwritten.' }
	Set-Content -LiteralPath (Join-Path $root 'fail') -Value ''
	$params.CurrentVersion = '1.0.1'
	$params.NextVersion = '1.0.2'
	try {
		& (Join-Path $mac 'upgrade-mac.ps1') @params
		throw 'Expected packaging to fail.'
	}
	catch { if ($_.Exception.Message -ne 'Simulated notarization failure.') { throw } }
	if ((Get-Content -LiteralPath $feed -Raw) -cne $original -or
		(Test-Path -LiteralPath (Join-Path $updates 'app_v1.0.1_to_v1.0.2.dmg'))) { throw 'Unverified release changed the update feed.' }
	Write-Host 'macOS complete bundle upgrade checks passed.'
}
finally {
	if ((Resolve-Path -LiteralPath $root).Path -eq $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
