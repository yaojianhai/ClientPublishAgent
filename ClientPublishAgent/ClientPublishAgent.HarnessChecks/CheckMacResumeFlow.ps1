$ErrorActionPreference = 'Stop'
$scripts = Join-Path (Split-Path $PSScriptRoot) 'ClientPublishAgent/Scripts/Desktop'
$test = Join-Path ([IO.Path]::GetTempPath()) ('mac-resume-flow-' + [guid]::NewGuid().ToString('N'))
$mac = Join-Path $test 'mac-package'
$root = Join-Path $test 'osx-arm64'
$stage = Join-Path $root 'StagingRelease'
$pending = Join-Path $root ('.mac-notary-' + [guid]::NewGuid().ToString('N'))
$previousUpgradeType = $env:CLIENT_PUBLISH_UPGRADE_TYPE
$previousDescription = $env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION
try {
	$env:CLIENT_PUBLISH_UPGRADE_TYPE = 'mandatory'
	$env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION = "批量上传研报`n支持对比多家公司"
	New-Item -ItemType Directory -Path $mac,$stage,$pending -Force | Out-Null
	foreach ($name in 'backup-staging-release.ps1','publish-root-config.ps1','publish-openclaw.ps1','complete-upgrade-installer.ps1') {
		Copy-Item (Join-Path $scripts $name) -Destination $test
	}
	foreach ($name in 'mac-publish&upgrade&package.ps1','upgrade-mac.ps1') {
		Copy-Item -LiteralPath (Join-Path $scripts "mac-package/$name") -Destination $mac
	}
	# 测试映像是文本，模拟 Mac 挂载与签名检查，保留升级入口的版本和升级类型判断。
	$upgradeScript = Join-Path $mac 'upgrade-mac.ps1'
	$mock = 'function Assert-MacProductionUpgrade($Image,$BaselineImage,$From,$To,$Runtime,$Bundle) { if (![IO.File]::Exists($Image) -or $Bundle -cne "com.gildata.warrenqf1") { throw "无效的正式版测试映像。" } }'
	$fixture = [IO.File]::ReadAllText($upgradeScript).Replace('function Resolve-MacDeltaBaseline {', $mock + "`nfunction Resolve-MacDeltaBaseline {")
	[IO.File]::WriteAllText($upgradeScript,$fixture,[Text.UTF8Encoding]::new($true))
	. (Join-Path $test 'publish-openclaw.ps1')
	# 此用例隔离站点请求，真实入口校验由 CheckDesktopOssHost 覆盖。
	Add-Content -LiteralPath (Join-Path $test 'publish-root-config.ps1') -Value 'function Confirm-DesktopOssHost($src,$rid,$address,$mode) { Resolve-DesktopOssHost $rid $address $mode }'
	function uname { $global:LASTEXITCODE=0; 'arm64' }
	function Initialize-MacBinaryDeltaTool { return }
	Set-Content (Join-Path $mac 'publish-mac.ps1') "throw 'Retry must not publish again'"
	Set-Content (Join-Path $mac 'package-mac.ps1') @'
param($ResumeDmgNotarization,$OutputDirectory)
if (-not $ResumeDmgNotarization -or -not (Test-Path -LiteralPath $ResumeDmgNotarization)) { throw 'Missing resume record' }
$state = Get-Content $ResumeDmgNotarization -Raw | ConvertFrom-Json
[void][IO.Directory]::CreateDirectory($OutputDirectory)
Set-Content (Join-Path $OutputDirectory $state.FileName) 'resumed signed DMG'
'@
	Set-Content (Join-Path $stage 'generalupdate.manifest.json') '{"clientVersion":"1.0.1"}'
	$state = @{ Profile='test'; Identity='fixture'; FileName='WarrenqF1-1.0.1-osx-arm64.dmg'; Bundle='com.gildata.warrenqf1'; StagingHash=(Get-OpenClawTreeHash $stage) }
	$state | ConvertTo-Json | Set-Content (Join-Path $pending 'resume.json')
	$wrapper = Join-Path $mac 'mac-publish&upgrade&package.ps1'
	Set-Content (Join-Path $test 'publish-upgrade-archive.ps1') @'
param($RootDirectory,$RuntimeIdentifier,$CurrentVersion,$NextVersion,$Installer)
if ($RuntimeIdentifier -ne 'osx-arm64' -or !(Test-Path (Join-Path $RootDirectory "back_$NextVersion"))) { throw 'Upload must follow backup' }
if (!$Installer -or (Test-Path (Join-Path $Installer.OutputDirectory "WarrenqF1-$NextVersion-$RuntimeIdentifier.dmg"))) { throw '安装包提前输出' }
$archive = Join-Path $RootDirectory "$RuntimeIdentifier-$NextVersion.zip"
[IO.Compression.ZipFile]::CreateFromDirectory((Join-Path $RootDirectory 'OutputPatchPackage'),$archive)
Add-Content (Join-Path $RootDirectory 'uploads') "$RuntimeIdentifier-$NextVersion.zip"
$state = @{Current=$CurrentVersion;Next=$NextVersion;Installer=$Installer}
& (Join-Path $PSScriptRoot 'complete-upgrade-installer.ps1') -RootDirectory $RootDirectory -RuntimeIdentifier $RuntimeIdentifier -Archive $archive -State $state
'@
	$params = @{ CurrentVersion='1.0.0'; NextVersion='1.0.1'; RootDirectory=$root; SigningIdentity='fixture'; NotaryKeychainProfile='test'; RuntimeIdentifier='osx-arm64'; PackageType='upgrade-installer'; OssHost='https://example.test/osx-arm64' }
	try { & $wrapper @params; throw 'duplicate accepted' } catch { if ($_.Exception.Message -notmatch '继续公证') { throw } }
	try { & $wrapper @params -ResumeFailed -ArtifactEnvironment Production; throw 'wrong environment accepted' }
	catch { if ($_.Exception.Message -notmatch '环境依赖') { throw } }
	Set-Content (Join-Path $stage 'unexpected') 'modified'
	try { & $wrapper @params -ResumeFailed; throw 'changed staging accepted' } catch { if ($_.Exception.Message -notmatch '暂存内容无法匹配') { throw } }
	Remove-Item -LiteralPath (Join-Path $stage 'unexpected')
	$env:MAC_BINARY_DELTA_TOOL = $null
	& $wrapper @params -ResumeFailed
	if ((Get-Content (Join-Path $root 'uploads') -Raw).Trim() -cne 'osx-arm64-1.0.1.zip') { throw 'Expected one upload' }
	foreach ($file in 'OutputPatchPackage/mac_app_update.json','OutputPatchPackage/app_v1.0.0_to_v1.0.1.dmg','output/WarrenqF1-1.0.1-osx-arm64.dmg','back_1.0.1/generalupdate.manifest.json') {
		if (-not [IO.File]::Exists((Join-Path $root $file))) { throw "Missing $file" }
	}
	Write-Host 'macOS combined release resume flow passed.'
} finally {
	$env:CLIENT_PUBLISH_UPGRADE_TYPE = $previousUpgradeType
	$env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION = $previousDescription
	if ((Resolve-Path -LiteralPath $test).Path -eq [IO.Path]::GetFullPath($test)) { Remove-Item -LiteralPath $test -Recurse -Force }
}
