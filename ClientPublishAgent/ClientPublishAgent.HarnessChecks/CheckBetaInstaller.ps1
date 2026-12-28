param([string]$BetaIcon, [switch]$ExerciseInstaller)
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw '请在装有 NSIS 的 Windows 上运行。' }
$scripts = Join-Path (Split-Path $PSScriptRoot) 'ClientPublishAgent/Scripts/Desktop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('beta-installer-' + [guid]::NewGuid().ToString('N'))
$win = Join-Path $root 'win-package'
$stable = Join-Path $root 'WarrenqF1/win-x64'
$beta = Join-Path $root 'WarrenqF1-Beta/win-x64'
function Invoke-InstallerProbe([string]$File, [string]$Arguments = '', [switch]$ExpectFailure) {
	$options = @{ FilePath=$File; PassThru=$true; WindowStyle='Hidden' }
	if ($Arguments) { $options.ArgumentList = $Arguments }
	$process = Start-Process @options
	if (!$process.WaitForExit(20000)) { $process.Kill(); throw "测试安装程序未退出：$File" }
	if (($process.ExitCode -ne 0) -ne $ExpectFailure.IsPresent) { throw "测试安装程序退出码异常：$($process.ExitCode)" }
}

try {
	[void][IO.Directory]::CreateDirectory($win)
	Copy-Item -LiteralPath "$scripts/publish-root-config.ps1" -Destination $root
	. "$root/publish-root-config.ps1"
	foreach ($rid in 'win-x64','win-arm64','linux-x64','linux-arm64','osx-x64','osx-arm64') {
		$expected = Join-Path $root "WarrenqF1-Beta/$rid"
		foreach ($path in (Join-Path $root "WarrenqF1/$rid"), (Join-Path $root 'WarrenqF1'), "$expected/") {
			if ((Get-BetaPublishRoot $path $rid) -cne $expected) { throw "测试版路径错误：$path" }
		}
		Assert-DesktopPublishRoot $expected $rid -Beta
		Assert-DesktopPublishRoot (Join-Path $root "WarrenqF1/$rid") $rid
		try { Assert-DesktopPublishRoot $expected $rid; throw "正式版使用了测试目录：$rid" }
		catch { if ($_.Exception.Message -notlike '*正式版不能使用测试版发布目录*') { throw } }
		try { Assert-BetaPublishRoot (Join-Path $root "WarrenqF1/$rid") $rid; throw "使用了正式目录：$rid" }
		catch { if ($_.Exception.Message -notlike '*独立*') { throw } }
	}
	foreach ($name in 'publish-upgrade-package-win-x64.ps1','upgrade-win-x64.ps1','publish-config.ps1','release-windows.ps1','Beta.nsi','InstallGuard.nsh','image') {
		Copy-Item -LiteralPath "$scripts/win-package/$name" -Destination $win -Recurse
	}
	# 只编译目录检查函数和一个无写操作的静默探针，不安装文件，不访问真实卸载注册表。
	. "$win/release-windows.ps1"
	$nsis = Resolve-WindowsNsis
	$guard = [IO.File]::ReadAllText("$win/InstallGuard.nsh")
	$guard = $guard.Replace('C:\GILDATA\WarrenqF1', "$root\reserved").Replace('$LOCALAPPDATA\Programs\GILDATA\WarrenqF1Beta', "$root\reserved")
	$guard = $guard -replace '(?m)^\s*ReadRegStr [^\r\n]*', ('    StrCpy $$4 "' + $root + '\other"')
	if ($guard -match 'ReadRegStr|WriteReg|FileOpen|SetOutPath') { throw '目录探针未隔离。' }
	Set-Content -LiteralPath "$win/probe.nsh" -Value $guard -Encoding utf8BOM
	$probe = @'
RequestExecutionLevel user
SilentInstall silent
OutFile "guard.exe"
!include "probe.nsh"
Section
    Call CheckInstallSeparation
SectionEnd
'@
	[void][IO.Directory]::CreateDirectory("$root\existing")
	[IO.File]::WriteAllText("$root\existing\WarrenqF1.Desktop.exe",'fixture')
	foreach ($variant in 'stable','beta') {
		Set-Content -LiteralPath "$win/guard.nsi" -Value $probe -Encoding utf8BOM
		$flags = @('/V2')
		if ($variant -eq 'beta') { $flags += '/DBETA_DIR=fixture' }
		& $nsis @flags "$win/guard.nsi"
		if ($LASTEXITCODE) { throw '无法编译目录检查探针。' }
		foreach ($path in 'reserved','reserved\child','other','OTHER\child','existing\child') {
			Invoke-InstallerProbe "$win\guard.exe" "/S /D=$root\$path" -ExpectFailure
		}
		Invoke-InstallerProbe "$win\guard.exe" "/S /D=$root\other-beta"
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
	$template = Get-Content -LiteralPath "$win/Beta.nsi" -Raw
	if ($template -notmatch '(?s)MUI_PAGE_LICENSE.*!insertmacro MUI_PAGE_DIRECTORY\b.*MUI_PAGE_INSTFILES' -or
		$template -match 'StrCpy\s+\$INSTDIR\s+') { throw '测试版缺少目录选择页或会覆盖所选目录。' }
	if ($ExerciseInstaller) {
		# 仅在临时副本中重定向快捷方式、注册表和默认目录，自动操作真实 NSIS 向导。
		$key = 'Software\' + (Split-Path $root -Leaf)
		$dest = "$root\安装 目录\WarrenqF1Beta"
		[void][IO.Directory]::CreateDirectory($dest)
		$probe = $template.Replace('$LOCALAPPDATA\Programs\GILDATA', "$root\default").Replace(
			'Software\Microsoft\Windows\CurrentVersion\Uninstall\GILDATAWarrenqF1Beta', $key).Replace(
			'$DESKTOP', $root).Replace('$SMPROGRAMS', $root)
		if (!$probe.Contains($key) -or $probe -match '\$(LOCALAPPDATA|DESKTOP|SMPROGRAMS)') { throw '安装测试未隔离。' }
		$probe = $probe.Replace('!insertmacro MUI_PAGE_LICENSE', "!define MUI_PAGE_CUSTOMFUNCTION_SHOW NextPage`n!insertmacro MUI_PAGE_LICENSE").Replace(
			'!insertmacro MUI_PAGE_DIRECTORY', "!define MUI_PAGE_CUSTOMFUNCTION_SHOW SelectDirectory`n!insertmacro MUI_PAGE_DIRECTORY").Replace(
			'!insertmacro MUI_PAGE_FINISH', 'AutoCloseWindow true')
		$probe += @'

Function NextPage
    System::Call 'user32::PostMessageW(p $HWNDPARENT, i 0x408, p 1, p 0)'
FunctionEnd
Function SelectDirectory
    StrCmp $mui.DirectoryPage.BrowseButton 0 0 +2
    Quit
    SendMessage $mui.DirectoryPage.Directory ${WM_SETTEXT} 0 "STR:__DEST__"
    Call NextPage
FunctionEnd
'@.Replace('__DEST__', $dest)
		try {
			Set-Content -LiteralPath "$win/Beta.nsi" -Value $probe -Encoding utf8BOM
			. "$win/release-windows.ps1"
			New-WindowsInstaller "$beta\StagingRelease" '1.0.1' "$root\probe.exe" -Beta
			Invoke-InstallerProbe "$root\probe.exe"
			if ((Get-ItemPropertyValue "HKCU:\$key" InstallLocation) -ne $dest -or
				!(Test-Path "$dest\WarrenqF1.Desktop.exe")) { throw '未安装到向导中输入的中文目录。' }
			Invoke-InstallerProbe "$root\probe.exe" '/S'
			if (Test-Path "$root\default") { throw '重装时未沿用所选目录。' }
			Invoke-InstallerProbe "$root\probe.exe" "/S /D=$([IO.Path]::GetFullPath($stable))" -ExpectFailure
			Invoke-InstallerProbe "$dest\uninst.exe" "/S _?=$dest"
			if ((Test-Path "$dest\WarrenqF1.Desktop.exe") -or (Test-Path "HKCU:\$key")) { throw '卸载未清理所选目录或注册信息。' }
			Write-Host '测试版目录选择、重装、拒绝覆盖正式目录、卸载检查通过。'
		} finally {
			Set-Content -LiteralPath "$win/Beta.nsi" -Value $template -Encoding utf8BOM
			if (Test-Path "HKCU:\$key") { Remove-Item -LiteralPath "HKCU:\$key" -Force }
		}
	}
	if ((Test-Path "$beta/OldRelease") -or (Test-Path "$beta/OutputPatchPackage/oss_config.json")) { throw 'beta 创建了升级基线或清单。' }
	$options.NextVersion = '1.0.2'
	$options.RootDirectory = $beta
	& $entry @options -PackageType upgrade-installer
	$manifest = Get-Content -LiteralPath "$beta/OldRelease/generalupdate.manifest.json" -Raw | ConvertFrom-Json
	if ($manifest.clientVersion -ne '1.0.2' -or !(Test-Path "$beta/output/setup/1.0.2-beta.exe")) { throw 'beta 首次组合发布未创建独立升级基线和安装包。' }
	if ($manifest.channel -cne 'beta') { throw 'beta 版本清单缺少渠道。' }
	# 在手工包装及补做入口检查错配，拒绝时原清单和基线必须不变。
	$probeRoot = Join-Path $root 'probe/win-x64'
	$stage = [IO.Directory]::CreateDirectory((Join-Path $probeRoot 'StagingRelease')).FullName
	$original = '{"clientVersion":"1.0.1"}'
	[IO.File]::WriteAllText("$stage/generalupdate.manifest.json", $original)
	Set-Content -LiteralPath "$stage/update-settings.json" -Value '{"Channel":"beta"}'
	try {
		& "$win/upgrade-win-x64.ps1" -RootDirectory $probeRoot -PackageType installer -CurrentVersion 1.0.1 -NextVersion 1.0.2
		throw '正式安装包误用了测试版暂存文件。'
	} catch { if ($_.Exception.Message -notlike '*发布渠道与 stable 不一致*') { throw } }
	if ([IO.File]::ReadAllText("$stage/generalupdate.manifest.json") -cne $original) { throw '错误渠道破坏了现有清单。' }
	Set-Content -LiteralPath "$stage/update-settings.json" -Value '{}'
	Assert-DesktopPublishRoot $probeRoot 'win-x64'
	Copy-Item -LiteralPath "$beta/OldRelease" -Destination "$probeRoot/OldRelease" -Recurse
	try { Assert-DesktopPublishRoot $probeRoot 'win-x64'; throw '正式版接受了 beta 基线。' }
	catch { if ($_.Exception.Message -notlike '*发布渠道与 stable 不一致*') { throw } }
	[IO.File]::WriteAllText("$beta/OldRelease/generalupdate.manifest.json", $original)
	try { Assert-DesktopPublishRoot $beta 'win-x64' -Beta; throw 'beta 接受了无渠道的正式基线。' }
	catch { if ($_.Exception.Message -notlike '*发布渠道与 beta 不一致*') { throw } }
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
