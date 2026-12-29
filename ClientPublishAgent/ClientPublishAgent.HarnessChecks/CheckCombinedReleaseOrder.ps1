# 在 Windows 上用真实差分工具和归档脚本测试提交顺序。仅替换网络、平台探测和安装器。
$ErrorActionPreference = 'Stop'
if (!$IsWindows) { throw '此检查使用 Windows 差分工具。' }
$scripts = Join-Path (Split-Path $PSScriptRoot) 'ClientPublishAgent/Scripts/Desktop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('release-order-' + [guid]::NewGuid().ToString('N'))
$win = Join-Path $root 'win-package'
$linux = Join-Path $root 'linux-package'
function Expect-Failure([scriptblock]$Action,[string]$Message) {
	try { & $Action }
	catch { if (!$_.Exception.Message.Contains($Message)) { throw }; return }
	throw "未出现预期失败 $Message"
}
function realpath { $global:LASTEXITCODE=0; [IO.Path]::GetFullPath($args[-1]) }
$previousUpgradeType = $env:CLIENT_PUBLISH_UPGRADE_TYPE
$previousDescription = $env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION
try {
	$env:CLIENT_PUBLISH_UPGRADE_TYPE = 'optional'
	$env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION = "批量上传研报`n支持对比多家公司"
	New-Item -ItemType Directory -Path $win,$linux | Out-Null
	foreach ($name in 'publish-root-config.ps1','backup-staging-release.ps1','publish-openclaw.ps1','complete-upgrade-installer.ps1') {
		Copy-Item -LiteralPath (Join-Path $scripts $name) -Destination $root
	}
	foreach ($name in 'upgrade-win-x64.ps1','release-windows.ps1','publish-config.ps1','GeneralUpdate.Tools.Cmd.exe') {
		Copy-Item -LiteralPath (Join-Path $scripts "win-package/$name") -Destination $win
	}
	foreach ($name in 'linux-common.ps1','linux-upgrade&package.ps1','upgrade-linux.ps1') {
		Copy-Item -LiteralPath (Join-Path $scripts "linux-package/$name") -Destination $linux
	}
	$uploader = Join-Path $root 'publish-upgrade-archive.ps1'
	$original = [IO.File]::ReadAllText((Join-Path $scripts 'publish-upgrade-archive.ps1'))
	$start = $original.IndexOf('function Send-UpgradeArchive(')
	$end = $original.IndexOf('$directory = Join-Path ([IO.Path]::GetFullPath($RootDirectory))')
	if ($start -lt 0 -or $end -le $start) { throw '找不到制品库调用边界。' }
	$fake = @'
function Send-UpgradeArchive($Path,$Hash) {
	if ((Get-FileHash $Path).Hash -ne $Hash) { throw '无效归档' }
	if (Test-Path (Join-Path $RootDirectory 'blockUpload')) { throw '模拟上传失败' }
	Add-Content (Join-Path $RootDirectory 'steps') 'uploaded'
}
'@
	$body = $original.Substring(0,$start) + $fake + [Environment]::NewLine + $original.Substring($end)
	if ($body.Contains('repo.gildata.com')) { throw '不允许连接真实仓库。' }
	Set-Content -LiteralPath $uploader -Value $body
	Add-Content -LiteralPath (Join-Path $win 'release-windows.ps1') -Value @'
function Resolve-WindowsNsis { 'fixture' }
function New-WindowsInstaller($Staging,$Version,$Destination) {
	Add-Content (Join-Path $Root 'steps') 'installer'
	if (Test-Path (Join-Path $Root 'blockInstaller')) { throw '模拟安装失败' }
	Copy-Item (Join-Path $Staging 'new.txt') $Destination
}
'@
	Add-Content -LiteralPath (Join-Path $linux 'linux-common.ps1') -Value @'
function Get-LinuxRuntimeIdentifier { 'linux-x64' }
function Test-LinuxExecutable { }
function Set-LinuxExecutablePermission { }
'@
	[void][IO.Directory]::CreateDirectory((Join-Path $linux 'x64'))
	Copy-Item (Join-Path $win 'GeneralUpdate.Tools.Cmd.exe') (Join-Path $linux 'x64/GeneralUpdate.Tools.Cmd.exe')
	Set-Content (Join-Path $linux 'package-linux.ps1') @'
param($RootDirectory,$OutputDirectory,$PublishDirectory,$BundleIdentifier)
Add-Content (Join-Path $RootDirectory 'steps') 'installer'
if (Test-Path (Join-Path $RootDirectory 'blockInstaller')) { throw '模拟安装失败' }
if ($BundleIdentifier -ne 'com.example.f1') { throw '丢失 BundleIdentifier' }
[void][IO.Directory]::CreateDirectory($OutputDirectory)
Copy-Item (Join-Path $PublishDirectory 'new.txt') (Join-Path $OutputDirectory 'test.deb')
'@
	foreach ($rid in 'win-x64','linux-x64') {
		foreach ($scenario in 'success','retry','full') {
			$target=Join-Path $root "$rid-$scenario"
			$steps=Join-Path $target 'steps'
			$patches=Join-Path $target 'OutputPatchPackage'
			$upload=Join-Path $patches ".$rid.upload.json"
			$installer=Join-Path $patches ".$rid.installer.json"
			$stage=Join-Path $target 'StagingRelease'
			$old=Join-Path $target 'OldRelease'
			New-Item -ItemType Directory -Path $old,(Join-Path $stage 'update') -Force | Out-Null
			if ($scenario -ne 'full') { Set-Content (Join-Path $old 'generalupdate.manifest.json') '{"clientVersion":"1.0.1"}' }
			$ext=if ($rid -eq 'win-x64') { '.exe' } else { '' }
			foreach ($file in "WarrenqF1.Desktop$ext","update/WarrenqF1.Updater$ext",'new.txt') { Set-Content (Join-Path $stage $file) 'original' }
			Set-Content (Join-Path $stage 'update-settings.json') '{}'
			$opts=@{RuntimeIdentifier=$rid;CurrentVersion='1.0.1';NextVersion='1.0.2';RootDirectory=$target;OssHost="https://example.test/$rid"}
			if ($scenario -eq 'full') { $opts.CurrentVersion = '1.0.0' }
			if ($rid -eq 'win-x64') {
				$wrapper=Join-Path $win 'upgrade-win-x64.ps1'
				$opts.PackageType='upgrade-installer'
				$output=Join-Path $target 'output/setup/1.0.2.exe'
			} else {
				$wrapper=Join-Path $linux 'linux-upgrade&package.ps1'
				$opts.BundleIdentifier='com.example.f1'
				$output=Join-Path $target 'output/test.deb'
			}
			$again=@{Retry=$true;RuntimeIdentifier=$rid;RootDirectory=$target}
			if ($scenario -eq 'success') {
				& $wrapper @opts
				if ((Test-Path $upload) -or (Test-Path $installer) -or ((Get-Content $steps) -join ',') -ne 'uploaded,installer' -or
					(Get-Content $output -Raw).Trim() -cne 'original') { throw '安装器必须在一次成功上传后执行。' }
				continue
			}
			Set-Content (Join-Path $target 'blockUpload') '1'
			Expect-Failure { & $wrapper @opts } '模拟上传失败'
			if ((Test-Path $steps) -or !(Test-Path $upload) -or (Test-Path $output)) { throw '上传失败仍执行安装包' }
			if ($scenario -eq 'full') {
				$zip = [IO.Compression.ZipFile]::OpenRead((Join-Path $patches "$rid-1.0.2.zip"))
				try {
					if ($zip.Entries.Count -ne 2 -or !$zip.GetEntry('full_v1.0.2.zip')) { throw '无基线升版必须交付完整包和清单。' }
					$reader = [IO.StreamReader]::new($zip.GetEntry('oss_config.json').Open())
					try { $records = @($reader.ReadToEnd() | ConvertFrom-Json) } finally { $reader.Dispose() }
					if ($records.Count -ne 1 -or $records[0].Deltas.Count -or $records[0].PacketName -cne 'full_v1.0.2' -or
						$records[0].IsMandatory -ne $false -or $records[0].Description -cne $env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION -or
						$records[0].Url -cne "https://example.test/$rid/full_v1.0.2.zip") { throw '完整升级清单不符合预期。' }
				} finally { $zip.Dispose() }
			}
			[IO.File]::Delete((Join-Path $target 'blockUpload'))
			Set-Content (Join-Path $target 'blockInstaller') '1'
			Expect-Failure { & $uploader @again } '模拟安装失败'
			if ((Test-Path $upload) -or !(Test-Path $installer) -or ((Get-Content $steps) -join ',') -ne 'uploaded,installer') { throw '上传成功后未正确记录安装包状态' }
			[IO.File]::Delete((Join-Path $target 'blockInstaller'))
			Set-Content (Join-Path $stage 'new.txt') 'changed'
			& $uploader @again
			if ((Test-Path $installer) -or ((Get-Content $steps) -join ',') -ne 'uploaded,installer,installer' -or
				(Get-Content $output -Raw).Trim() -cne 'original') { throw '补做安装包重复上传或使用错误内容' }
		}
		Write-Host "$rid 组合任务顺序与失败重试通过"
	}
} finally {
	$env:CLIENT_PUBLISH_UPGRADE_TYPE = $previousUpgradeType
	$env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION = $previousDescription
	if ((Resolve-Path -LiteralPath $root).Path -ceq [IO.Path]::GetFullPath($root)) { Remove-Item -LiteralPath $root -Recurse -Force }
}
