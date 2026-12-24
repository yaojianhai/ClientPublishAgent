param([string]$BetaIcon)
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw '请在装有 NSIS 的 Windows 上运行。' }
$scripts = Join-Path (Split-Path $PSScriptRoot) 'ClientPublishAgent/Scripts/Desktop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('beta-installer-' + [guid]::NewGuid().ToString('N'))
$win = Join-Path $root 'win-package'
$stable = Join-Path $root 'WarrenqF1/win-x64'
$beta = Join-Path $root 'WarrenqF1-Beta/win-x64'
try {
	[void][IO.Directory]::CreateDirectory($win)
	Copy-Item -LiteralPath "$scripts/publish-root-config.ps1" -Destination $root
	. "$root/publish-root-config.ps1"
	foreach ($rid in 'win-x64','win-arm64','linux-x64','linux-arm64','osx-x64','osx-arm64') {
		$expected = Join-Path $root "WarrenqF1-Beta/$rid"
		foreach ($path in (Join-Path $root "WarrenqF1/$rid"), (Join-Path $root 'WarrenqF1'), "$expected/") {
			if ((Get-BetaPublishRoot $path $rid) -cne $expected) { throw "测试版路径错误：$path" }
		}
		Assert-BetaPublishRoot $expected $rid
		try { Assert-BetaPublishRoot (Join-Path $root "WarrenqF1/$rid") $rid; throw "使用了正式目录：$rid" }
		catch { if ($_.Exception.Message -notlike '*独立*') { throw } }
	}
	foreach ($name in 'publish-upgrade-package-win-x64.ps1','upgrade-win-x64.ps1','publish-config.ps1','release-windows.ps1','Beta.nsi','image') {
		Copy-Item -LiteralPath "$scripts/win-package/$name" -Destination $win -Recurse
	}
	# 仅暂存目录提供图标，防止回归到安装脚本目录中的正式图标。
	if (!$BetaIcon) { $BetaIcon = "$win/image/warrenq.ico" }
	Copy-Item -LiteralPath $BetaIcon -Destination "$win/fixture.ico"
	Rename-Item -LiteralPath "$win/image/warrenq.ico" -NewName 'stable.ico'
	# 仅替换下载和编译环节，其余使用真实安装入口及 NSIS，不运行生成的安装程序。
	Set-Content -LiteralPath "$win/publish-win-x64.ps1" -Value @'
param($RootDirectory, [switch]$Beta)
if (-not $Beta) { throw '未传递 beta 参数。' }
$stage = [IO.Directory]::CreateDirectory((Join-Path $RootDirectory 'StagingRelease')).FullName
Copy-Item -LiteralPath "$PSScriptRoot/fixture.ico" -Destination "$stage/warrenq.ico" -Force
Set-Content -LiteralPath "$stage/WarrenqF1.Desktop.exe" -Value 'fixture'
Set-Content -LiteralPath "$stage/update-settings.json" -Value '{"Enabled":true,"AutoInstall":true,"Channel":"beta","AppSecretKey":"fixture"}'
'@
	foreach ($path in 'OldRelease/generalupdate.manifest.json','OutputPatchPackage/oss_config.json','output/setup/1.0.1.exe','back_1.0.1/marker') {
		[void][IO.Directory]::CreateDirectory((Split-Path "$stable/$path"))
		Set-Content -LiteralPath "$stable/$path" -Value 'stable'
	}
	$entry = Join-Path $win 'publish-upgrade-package-win-x64.ps1'
	$options = @{ RootDirectory=$stable; CurrentVersion='1.0.0'; NextVersion='1.0.1'; RuntimeIdentifier='win-x64'; Beta=$true }
	& $entry @options -PackageType installer
	$exe = Get-Item -LiteralPath "$beta/output/setup/1.0.1-beta.exe"
	if ($exe.VersionInfo.ProductName -cne 'Warrenq F1 beta') { throw '安装包名称错误。' }
	if ((Test-Path "$beta/OldRelease") -or (Test-Path "$beta/OutputPatchPackage/oss_config.json")) { throw 'beta 创建了升级基线或清单。' }
	$options.NextVersion = '1.0.2'
	$options.RootDirectory = $beta
	& $entry @options -PackageType upgrade-installer
	$manifest = Get-Content -LiteralPath "$beta/OldRelease/generalupdate.manifest.json" -Raw | ConvertFrom-Json
	if ($manifest.clientVersion -ne '1.0.2' -or !(Test-Path "$beta/output/setup/1.0.2-beta.exe")) { throw 'beta 首次组合发布未创建独立升级基线和安装包。' }
	if ($manifest.channel -cne 'beta') { throw 'beta 版本清单缺少渠道。' }
	$files = @(Get-ChildItem -LiteralPath $stable -File -Recurse -Force)
	if ($files.Count -ne 4 -or ($files | Where-Object { (Get-Content -LiteralPath $_.FullName) -cne 'stable' })) { throw '正式版文件被修改。' }
	[void][IO.Directory]::CreateDirectory("$root/src/WarrenqF1/Configs")
	Set-Content "$root/src/WarrenqF1/Configs/sites.json" '{"ServerGroups":[{"GroupKey":"DebugServers","Sites":[{},{"Name":"NGFT-Test","Protocol":"https","Server":"test.example.invalid","Port":443,"Url":"/serverlist"}]}]}'
	$fixtureHost = 'https://test.example.invalid/path/'
	function Invoke-RestMethod {
		param($Method,$Uri,$Body,$ContentType,$TimeoutSec,$ErrorAction)
		$request = $Body | ConvertFrom-Json
		if ($Method -ne 'Post' -or $Uri.AbsoluteUri -cne 'https://test.example.invalid/serverlist' -or $request.ServerNum -cne 'ServerList_Test1') { throw '测试站点请求错误。' }
		return @{code=200; data=@{serverlist=@(@{name='WarrenqF1Update';value=$fixtureHost})}}
	}
	if ((Resolve-BetaOssHost "$root/src" 'win-x64') -cne 'https://test.example.invalid/path/win-x64') { throw '测试升级地址错误。' }
	$fixtureHost = (Resolve-DesktopOssHost -RuntimeIdentifier 'win-x64') -replace '/win-x64$','/'
	try { Resolve-BetaOssHost "$root/src" 'win-x64'; throw '接受了正式地址。' }
	catch { if ($_.Exception.Message -notlike '*与正式版相同*') { throw } }
	$plan = $null
	Publish-DesktopArchive $beta 'win-x64' '1.0.2' '1.0.3' ([ref]$plan) -Beta
	if (!$plan.Beta) { throw '上传计划未保留 beta 渠道。' }
	Set-Content -LiteralPath "$beta/StagingRelease/update-settings.json" -Value '{"Enabled":true,"Channel":"stable"}'
	try { Assert-BetaSettings "$beta/StagingRelease"; throw '错误地接受了正式升级配置。' }
	catch { if ($_.Exception.Message -notlike '*beta 自动升级配置*') { throw } }
	Write-Host 'beta 安装包名称、输出隔离、升级配置和正式基线检查通过。'
} finally {
	if ([IO.Directory]::Exists($root)) { Remove-Item -LiteralPath $root -Recurse -Force }
}
