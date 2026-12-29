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
function Test-PathAwareDeletes {
	$baseline = Join-Path $root 'delta-baseline'
	$next = Join-Path $root 'delta-target'
	$work = Join-Path $root 'delta-out'
	$tool = Join-Path $desktop 'win-package/GeneralUpdate.Tools.Cmd.exe'
	$from = 'Addin/Office/packages/onlyoffice/9.4.0-develop/fonts/060'
	$to = 'Addin/Office/packages/onlyoffice/9.4.0-ce/fonts/002'
	$updater = 'update/WarrenqF1.Updater.exe'
	foreach ($pair in @(@($baseline,$from), @($next,$to), @($baseline,'keep.bin'), @($next,'keep.bin'), @($baseline,$updater), @($next,$updater))) {
		$file = Join-Path $pair[0] $pair[1]
		[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
		[IO.File]::WriteAllText($file, '相同内容')
	}
	$manifest = @{mainAppName='WarrenqF1.Desktop.exe'; updateAppName='WarrenqF1.Updater.exe'; updatePath='update/'; clientVersion='1.0.15'}
	$path = Join-Path $baseline 'generalupdate.manifest.json'
	$manifest | ConvertTo-Json | Set-Content -LiteralPath $path
	$argsForTool = @{Tool=$tool; OldDirectory=$baseline; StagingDirectory=$next; OutputDirectory=$work; OssHost='https://example.test/win-x64'}
	# 不能根据目标版本开启新模式，也不能让不匹配的基线通过。
	Test-Rejection { Invoke-DesktopDeltaPackage @argsForTool -CurrentVersion '1.0.15' -NextVersion '1.0.16' } '退出代码：2'
	Test-Rejection { Invoke-DesktopDeltaPackage @argsForTool -CurrentVersion '1.0.16' -NextVersion '1.0.17' } '退出代码：2'
	if (Test-Path $work) { throw '不兼容的基线不能生成差分包。' }
	$manifest.clientVersion = '1.0.16'
	$manifest | ConvertTo-Json | Set-Content -LiteralPath $path
	$manifest.clientVersion = '1.0.17'
	$manifest | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $next 'generalupdate.manifest.json')
	Invoke-DesktopDeltaPackage @argsForTool -CurrentVersion '1.0.16' -NextVersion '1.0.17'
	$package = Join-Path $work 'patch_v1.0.16_to_v1.0.17.zip'
	$zip = [IO.Compression.ZipFile]::OpenRead($package)
	try {
		$reader = [IO.StreamReader]::new($zip.GetEntry('generalupdate.delete.json').Open())
		try { $deleted = @($reader.ReadToEnd() | ConvertFrom-Json) } finally { $reader.Dispose() }
		if ($deleted.Count -ne 1 -or $deleted[0].RelativePath -cne $from -or
			$deleted[0].Hash -ne (Get-FileHash -LiteralPath (Join-Path $baseline $from)).Hash -or
			-not $zip.GetEntry($to) -or $zip.GetEntry('keep.bin')) { throw '同内容迁移的删除清单或补丁文件不正确。' }
	} finally { $zip.Dispose() }
}
$previousUpgradeType = $env:CLIENT_PUBLISH_UPGRADE_TYPE
$previousDescription = $env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION
try {
	$env:CLIENT_PUBLISH_UPGRADE_TYPE = 'optional'
	$env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION = "批量上传研报`n支持对比多家公司"
	Test-PathAwareDeletes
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
	# Simulate a locked feed during the last rename, after the baseline was replaced.
	$lock = [IO.File]::Open($feed, 'Open', 'Read', 'Read')
	try { Test-Rejection { Complete-WindowsRelease @parameters } 'Replace' } finally { $lock.Dispose() }
	Assert-Original
	$generated = $false
	Complete-WindowsRelease @parameters -GeneratedDelta ([ref]$generated)
	if (!$generated -or (Test-Path (Join-Path $root 'output/setup/1.0.1.exe'))) { throw '先提交升级包，不应调用 NSIS。' }
	$install = @{Root=$root; Current='1.0.0'; Next='1.0.1'; Kind='installer'; Backup=$false; InstallerSource=(Join-Path $root 'OldRelease')}
	Test-Rejection { Complete-WindowsRelease @install } 'NSIS fixture failure'
	if (!(Test-Path (Join-Path $patches 'patch_v1.0.0_to_v1.0.1.zip'))) { throw '安装失败不应回滚升级包。' }
	function New-WindowsInstaller { param($Staging,$Version,$Destination) Set-Content $Destination 'exe' }
	Complete-WindowsRelease @install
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
	$production = Join-Path $cache 'Production'
	[void][IO.Directory]::CreateDirectory($production)
	Copy-Item -LiteralPath (Join-Path $cache 'openclaw-release.tgz') -Destination (Join-Path $production 'openclaw-master.tgz')
	Copy-Item -LiteralPath (Join-Path $cache 'node_modules.7z') -Destination $production
	if (Test-WindowsRetry $checkpoint 'settings' $root $stage Production) { throw 'Test checkpoint used for production.' }
	Save-WindowsRetry "$checkpoint.prod" 'settings' $root $stage Production
	if (!(Test-WindowsRetry "$checkpoint.prod" 'settings' $root $stage Production)) { throw 'Production checkpoint not reusable.' }
	if (Test-WindowsRetry $checkpoint 'new settings' $root $stage) { throw 'Changed settings accepted.' }
	$script:dirty = $true
	if (Test-WindowsRetry $checkpoint 'settings' $root $stage) { throw 'Dirty source accepted.' }
	$script:dirty = $false
	Set-Content (Join-Path $stage 'sample.txt') 'tampered'
	if (Test-WindowsRetry $checkpoint 'settings' $root $stage) { throw 'Modified staging accepted.' }
	Write-Host 'Windows baseline, rollback and retry tests passed.'
} finally {
	$env:CLIENT_PUBLISH_UPGRADE_TYPE = $previousUpgradeType
	$env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION = $previousDescription
	if ((Resolve-Path -LiteralPath $root).Path -eq [IO.Path]::GetFullPath($root)) { Remove-Item -LiteralPath $root -Recurse -Force }
}
