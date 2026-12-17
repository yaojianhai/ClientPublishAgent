$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw 'This check needs Windows.' }
$desktop = Join-Path (Split-Path $PSScriptRoot) 'ClientPublishAgent/Scripts/Desktop'
. (Join-Path $desktop 'publish-root-config.ps1')
. (Join-Path $desktop 'win-package/release-windows.ps1')
$root = Join-Path ([IO.Path]::GetTempPath()) ('release test ' + [guid]::NewGuid().ToString('N'))
$stage = Join-Path $root 'StagingRelease'
$old = Join-Path $root 'OldRelease/generalupdate.manifest.json'
$patches = Join-Path $root 'OutputPatchPackage'
$feed = Join-Path $patches 'oss_config.json'
$parameters = @{Root=$root; Current='1.0.0'; Next='1.0.1'; Kind='upgrade-installer'; Backup=$true; HostUrl='https://example.test/win-x64'}
function Test-Rejection([scriptblock]$Run, [string]$Expected) {
	try { & $Run } catch {
		if ($_.Exception.Message -notmatch $Expected) { throw }
		return
	}
	throw "Expected failure: $Expected"
}
function Assert-Original {
	if ((Get-Content $old -Raw | ConvertFrom-Json).clientVersion -ne '1.0.0' -or
		[IO.File]::ReadAllText($feed) -ne '[]' -or
		(Test-Path (Join-Path $root 'back_1.0.1')) -or
		(Test-Path (Join-Path $patches 'patch_v1.0.0_to_v1.0.1.zip'))) { throw 'Original release was changed.' }
}
try {
	[void][IO.Directory]::CreateDirectory($stage)
	[void][IO.Directory]::CreateDirectory($patches)
	Set-Content (Join-Path $stage 'generalupdate.manifest.json') '{"clientVersion":"1.0.0"}'
	Set-Content (Join-Path $stage 'sample.txt') 'first'
	[IO.File]::WriteAllText($feed, '[]')
	Test-Rejection { Assert-WindowsRelease $root '1.0.0' '1.0.1' 'upgrade' $true } 'OldRelease 缺失'
	[IO.File]::Delete($feed)
	Complete-WindowsRelease $root '1.0.0' '1.0.0' 'upgrade' $true $parameters.HostUrl
	if (Test-Path $feed) { throw 'First release should only establish a baseline.' }
	[IO.File]::WriteAllText($feed, '[]')
	Set-Content (Join-Path $stage 'generalupdate.manifest.json') '{"clientVersion":"1.0.1"}'
	Set-Content (Join-Path $stage 'sample.txt') 'second'
	Test-Rejection { Assert-WindowsRelease $root '0.9.9' '1.0.1' 'upgrade' $true } '基线版本'
	if ($env:CPA_TEST_REAL_NSIS -eq '1') {
		New-WindowsInstaller $stage '1.0.1' (Join-Path $root 'test.exe')
		if ((Get-Item (Join-Path $root 'test.exe')).Length -lt 1000) { throw 'NSIS output missing.' }
		Write-Host 'NSIS smoke test passed.'
	}
	function Resolve-WindowsNsis { 'fixture' }
	function New-WindowsInstaller { throw 'NSIS fixture failure' }
	Test-Rejection { Complete-WindowsRelease @parameters } 'NSIS fixture failure'
	Assert-Original
	function New-WindowsInstaller { param($Staging,$Version,$Destination) Set-Content $Destination 'exe' }
	# Simulate a locked feed during the last rename, after the baseline was replaced.
	$lock = [IO.File]::Open($feed, 'Open', 'Read', 'Read')
	try { Test-Rejection { Complete-WindowsRelease @parameters } 'Replace' } finally { $lock.Dispose() }
	Assert-Original
	Complete-WindowsRelease @parameters
	if ((Get-Content $old -Raw | ConvertFrom-Json).clientVersion -ne '1.0.1' -or
		-not (Test-Path (Join-Path $root 'back_1.0.1/sample.txt')) -or
		-not (Test-Path (Join-Path $root 'output/setup/1.0.1.exe'))) { throw 'Release missing after retry.' }
	Test-Rejection { Complete-WindowsRelease @parameters } '已存在 back_'
	function git {
		$global:LASTEXITCODE = 0
		if ($args -contains 'rev-parse') { return 'fixture-head' }
		if ($script:dirty) { return ' M src/changed.cs' }
	}
	Set-Content -LiteralPath (Join-Path $stage 'WarrenqF1.Desktop.exe') 'executable fixture'
	$cache = Join-Path $root 'OpenClaw'
	[void][IO.Directory]::CreateDirectory($cache)
	foreach ($name in 'openclaw-release.tgz','node_modules.7z') { Set-Content (Join-Path $cache $name) 'fixture' }
	$checkpoint = Join-Path $root '.windows-retry.json'
	Save-WindowsRetry $checkpoint 'settings' $root $stage
	if (-not (Test-WindowsRetry $checkpoint 'settings' $root $stage)) { throw 'Matching checkpoint not reusable.' }
	if (Test-WindowsRetry $checkpoint 'new settings' $root $stage) { throw 'Changed settings accepted.' }
	$script:dirty = $true
	if (Test-WindowsRetry $checkpoint 'settings' $root $stage) { throw 'Dirty source accepted.' }
	$script:dirty = $false
	Set-Content (Join-Path $stage 'sample.txt') 'tampered'
	if (Test-WindowsRetry $checkpoint 'settings' $root $stage) { throw 'Modified staging accepted.' }
	Write-Host 'Windows baseline, rollback and retry tests passed.'
} finally {
	if ((Resolve-Path -LiteralPath $root).Path -eq [IO.Path]::GetFullPath($root)) { Remove-Item -LiteralPath $root -Recurse -Force }
}
