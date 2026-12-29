$ErrorActionPreference = "Stop"
$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) "ClientPublishAgent/Scripts/Desktop"
$root = Join-Path ([System.IO.Path]::GetTempPath()) ("desktop-oss-check-" + [guid]::NewGuid().ToString("N"))
$configDirectory = Join-Path $root "win-package"
New-Item -ItemType Directory -Path $configDirectory -Force | Out-Null
$previousUpgradeType = $env:CLIENT_PUBLISH_UPGRADE_TYPE
$previousDescription = $env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION
try {
	$env:CLIENT_PUBLISH_UPGRADE_TYPE = 'optional'
	$env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION = "批量上传研报`n支持对比多家公司"
	Copy-Item -LiteralPath (Join-Path $scripts "publish-root-config.ps1") -Destination $root
	Set-Content -LiteralPath (Join-Path $root 'publish-upgrade-archive.ps1') -Value @'
param($RootDirectory,$RuntimeIdentifier,$CurrentVersion,$NextVersion)
if (!(Test-Path (Join-Path $RootDirectory "OutputPatchPackage/patch_v${CurrentVersion}_to_v${NextVersion}.zip"))) { throw 'Unexpected upload' }
Add-Content (Join-Path $RootDirectory 'uploads') "$RuntimeIdentifier-$NextVersion.zip"
'@
	. (Join-Path $root "publish-root-config.ps1")
	function Assert-OssHistory {
		param([string]$Output, [string]$UpgradeScript, [hashtable]$Parameters)
		$patch = Join-Path $Output "OutputPatchPackage"
		$feed = Join-Path $patch "oss_config.json"
		$first = [IO.File]::ReadAllText($feed) | ConvertFrom-Json -NoEnumerate
		if ($first -isnot [array] -or $first.Count -ne 1) { throw "首次升级清单必须是 JSON 数组。" }
		$env:CLIENT_PUBLISH_UPGRADE_TYPE = 'mandatory'
		$env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION = '修复登录问题'
		Set-Content -LiteralPath (Join-Path $Output "StagingRelease/sample.txt") -Value "newer"
		& $UpgradeScript -CurrentVersion 1.0.1 -NextVersion 1.0.2 -RootDirectory $Output -BackupStagingRelease $false @Parameters
		$history = [IO.File]::ReadAllText($feed) | ConvertFrom-Json -NoEnumerate
		if ($history[0].IsMandatory -isnot [bool] -or $history[0].IsMandatory -or
			$history[0].Description -cne "批量上传研报`n支持对比多家公司" -or
			$history[1].IsMandatory -isnot [bool] -or !$history[1].IsMandatory -or
			$history[1].Description -cne '修复登录问题') { throw '升级记录的类型或简介不正确。' }
		$uploads = Get-Content -LiteralPath (Join-Path $Output 'uploads')
		$rid = if ($IsWindows) { 'win-x64' } else { 'linux-x64' }
		if (($uploads -join ',') -cne "$rid-1.0.1.zip,$rid-1.0.2.zip") { throw 'Missing or duplicate upload' }
		if ($history.Count -ne 2 -or ($history.Version -join ',') -cne '1.0.1,1.0.2' -or
			$history[0].Hash -cne $first[0].Hash -or -not (Test-Path -LiteralPath (Join-Path $patch 'patch_v1.0.0_to_v1.0.1.zip') -PathType Leaf)) {
			throw "OSS 升级清单未保留历史记录和历史差分包。"
		}
	}
	$config = Join-Path $configDirectory "publish-config.json"
	'{"RootDirectory":"D:\\Publish\\win-x64"}' | Set-Content -LiteralPath $config -Encoding utf8
	if ((Resolve-DesktopOssHost -RuntimeIdentifier win-x64) -cne "https://cloud.gildata.com/gil/upgrade/WarrenQ/WarrenqF1/win-x64") { throw "旧配置默认地址错误。" }
	'{"OssHost":"https://updates.example.test/custom/","TestOssHost":"https://test.example.test/feed/"}' | Set-Content -LiteralPath $config -Encoding utf8
	foreach ($runtime in @("win-x64", "win-arm64", "linux-x64", "linux-arm64", "osx-x64", "osx-arm64")) {
		if ((Resolve-DesktopOssHost -RuntimeIdentifier $runtime) -cne "https://updates.example.test/custom/$runtime") { throw "运行时地址错误：$runtime" }
		if ((Resolve-DesktopOssHost -RuntimeIdentifier $runtime -Beta $true) -cne "https://test.example.test/feed/$runtime") { throw "测试地址错误：$runtime" }
	}
	if ((Resolve-DesktopOssHost -RuntimeIdentifier linux-x64 -OssHost "http://override.test/full") -cne "http://override.test/full") { throw "显式地址被修改。" }
	foreach ($value in @('ftp://example.test/a', 'https://user:pass@example.test', 'https://example.test/a?token=x', 'https://example.test/linux-x64',
		'https://example.test/WIN-X64/', 'https://example.test/oss_config.json', 'https://example.test/win-x64/oss_config_beta.json')) {
		@{ OssHost = $value } | ConvertTo-Json | Set-Content -LiteralPath $config -Encoding utf8
		$rejected = $false
		try { Resolve-DesktopOssHost -RuntimeIdentifier linux-x64 | Out-Null } catch { $rejected = $true }
		if (-not $rejected) { throw "无效地址未拒绝：$value" }
	}
	foreach ($file in @("publish-root-config.ps1", "win-package/upgrade-win-x64.ps1", "linux-package/upgrade-linux.ps1", "mac-package/upgrade-mac.ps1")) {
		$tokens = $null; $errors = $null
		[System.Management.Automation.Language.Parser]::ParseFile((Join-Path $scripts $file), [ref]$tokens, [ref]$errors) | Out-Null
		if ($errors.Count -gt 0) { throw "脚本语法错误：$file $errors" }
	}
	if ($IsWindows) {
		foreach ($name in @("upgrade-win-x64.ps1", "release-windows.ps1", "publish-config.ps1", "GeneralUpdate.Tools.Cmd.exe")) {
			Copy-Item -LiteralPath (Join-Path $scripts "win-package/$name") -Destination $configDirectory
		}
		Copy-Item -LiteralPath (Join-Path $scripts "backup-staging-release.ps1") -Destination $root
		'{"OssHost":"https://updates.example.test/custom","TestOssHost":"https://test.example.test/feed"}' | Set-Content -LiteralPath $config -Encoding utf8
		foreach ($environment in 'Test','Production') {
			$betaRoot = Join-Path $root "$environment-Beta/win-x64"
			foreach ($folder in 'OldRelease','StagingRelease') {
				[void][IO.Directory]::CreateDirectory("$betaRoot/$folder")
				Set-Content "$betaRoot/$folder/update-settings.json" '{"Channel":"beta","Enabled":true,"AutoInstall":true,"AppSecretKey":"fixture"}'
				Set-Content "$betaRoot/$folder/sample.txt" $folder
			}
			Set-Content "$betaRoot/OldRelease/generalupdate.manifest.json" '{"channel":"beta","clientVersion":"1.0.0"}'
			$plan = $null
			& "$configDirectory/upgrade-win-x64.ps1" -Beta -ArtifactEnvironment $environment -CurrentVersion 1.0.0 -NextVersion 1.0.1 -RootDirectory $betaRoot -DeferredUpload ([ref]$plan)
			$expected = 'https://test.example.test/feed'
			$feed = Get-Content "$betaRoot/OutputPatchPackage/oss_config.json" -Raw
			if (!$plan.Beta -or !$feed.Contains("$expected/win-x64/")) { throw "Beta 升级清单地址错误 $environment" }
		}
		$output = Join-Path $root "output"
		$old = Join-Path $output "OldRelease"
		$staging = Join-Path $output "StagingRelease"
		New-Item -ItemType Directory -Path $old, $staging -Force | Out-Null
		Set-Content -LiteralPath (Join-Path $old 'generalupdate.manifest.json') -Value '{"clientVersion":"1.0.0"}'
		Set-Content -LiteralPath (Join-Path $old "sample.txt") -Value "old"
		Set-Content -LiteralPath (Join-Path $staging "sample.txt") -Value "new"
		& (Join-Path $configDirectory "upgrade-win-x64.ps1") -ArtifactEnvironment Test -CurrentVersion 1.0.0 -NextVersion 1.0.1 -RootDirectory $output -BackupStagingRelease $false
		$patch = Join-Path $output "OutputPatchPackage"
		if (-not (Test-Path -LiteralPath (Join-Path $patch "patch_v1.0.0_to_v1.0.1.zip") -PathType Leaf)) { throw "未生成升级差分包。" }
		$ossConfig = Get-Content -LiteralPath (Join-Path $patch "oss_config.json") -Raw
		if (-not $ossConfig.Contains("https://updates.example.test/custom/win-x64")) { throw "升级配置未包含用户指定的地址：$ossConfig" }
		Assert-OssHistory -Output $output -UpgradeScript (Join-Path $configDirectory "upgrade-win-x64.ps1") -Parameters @{}
		Copy-Item -LiteralPath (Join-Path $scripts 'win-package/publish-upgrade-package-win-x64.ps1') -Destination $configDirectory
		Set-Content -LiteralPath (Join-Path $configDirectory 'publish-win-x64.ps1') -Value 'param($RootDirectory) Set-Content (Join-Path $RootDirectory "StagingRelease/sample.txt") "next"'
		[void][IO.Directory]::CreateDirectory("$root/src/WarrenqF1/Configs")
		Set-Content "$root/src/WarrenqF1/Configs/sites.json" '{"ServerGroups":[{"GroupKey":"Servers","Sites":[{"Name":"NGFT","Protocol":"https","Server":"prod.invalid","Port":443,"Url":"/serverlist"}]},{"GroupKey":"DebugServers","Sites":[{},{"Name":"NGFT-Test","Protocol":"https","Server":"test.invalid","Port":443,"Url":"/serverlist"}]}]}'
		function Invoke-RestMethod {
			param($Method,$Uri,$Body,$ContentType,$TimeoutSec,$ErrorAction)
			$num = ($Body | ConvertFrom-Json).ServerNum
			if ($Uri.Host -eq 'prod.invalid' -and $num -eq 'ServerList_Test0') { $url = 'https://updates.example.test/custom/' }
			elseif ($Uri.Host -eq 'test.invalid' -and $num -eq 'ServerList_Test1') { $url = 'https://test.example.test/feed' }
			else { throw '站点选择错误' }
			$node = @{name='WarrenqF1Update';value=$url}
			switch ($fault) {
				'network' { throw 'network unavailable' }
				'missing' { return @{code=200;data=@{serverlist=@()}} }
				'duplicate' { return @{code=200;data=@{serverlist=@($node,$node)}} }
				'invalid' { $node.value = 'file:///bad' }
				'mismatch' { $node.value = 'https://test.example.test/Feed' }
			}
			return @{code=200;data=@{serverlist=@($node)}}
		}
		if ((Confirm-DesktopOssHost "$root/src" win-x64 '' $true) -cne 'https://test.example.test/feed/win-x64') { throw 'Beta 未校验测试站点' }
		if ((Confirm-DesktopOssHost "$root/src" win-x64 '' $false) -cne 'https://updates.example.test/custom/win-x64') { throw '生产环境地址错误' }
		$entry = Join-Path $configDirectory 'publish-upgrade-package-win-x64.ps1'
		$options = @{SourceDirectory="$root/src";CurrentVersion='1.0.2';NextVersion='1.0.3';RootDirectory=$output;PackageType='upgrade'}
		foreach ($fault in 'network','missing','duplicate','invalid','mismatch') {
			try { & $entry @options; throw "未阻止错误 $fault" }
			catch { if ($_.Exception.Message -notlike '*已停止发布*') { throw } }
			if ((Get-Content "$staging/sample.txt") -eq 'next' -or (Test-Path "$output/back_1.0.3")) { throw '校验失败仍继续编译或发布' }
		}
		$fault = $null
		& $entry @options
		$requests = @(Get-Content (Join-Path $output 'uploads'))
		if ($requests.Count -ne 3 -or $requests[-1] -cne 'win-x64-1.0.3.zip' -or !(Test-Path (Join-Path $output 'back_1.0.3'))) {
			throw 'Combined Windows wrapper failed to upload after commit'
		}
	}
	if ($IsLinux -and [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture -eq [System.Runtime.InteropServices.Architecture]::X64) {
		$linux = Join-Path $root "linux-package"
		New-Item -ItemType Directory -Path (Join-Path $linux "x64") -Force | Out-Null
		foreach ($name in @("upgrade-linux.ps1", "linux-common.ps1", "x64/GeneralUpdate.Tools.Cmd")) {
			Copy-Item -LiteralPath (Join-Path $scripts "linux-package/$name") -Destination (Join-Path $linux $name)
		}
		Copy-Item -LiteralPath (Join-Path $scripts "backup-staging-release.ps1") -Destination $root
		'{"OssHost":"https://updates.example.test/custom","TestOssHost":"https://test.example.test/feed"}' | Set-Content -LiteralPath $config -Encoding utf8
		$output = Join-Path $root "output"
		$old = Join-Path $output "OldRelease"
		$staging = Join-Path $output "StagingRelease"
		New-Item -ItemType Directory -Path $old, $staging -Force | Out-Null
		Set-Content -LiteralPath (Join-Path $old "sample.txt") -Value "old"
		Set-Content -LiteralPath (Join-Path $staging "sample.txt") -Value "new"
		& (Join-Path $linux "upgrade-linux.ps1") -RuntimeIdentifier linux-x64 -CurrentVersion 1.0.0 -NextVersion 1.0.1 -RootDirectory $output -BackupStagingRelease $false
		$patch = Join-Path $output "OutputPatchPackage"
		if (-not (Test-Path -LiteralPath (Join-Path $patch "patch_v1.0.0_to_v1.0.1.zip") -PathType Leaf)) { throw "未生成 Linux 升级差分包。" }
		$ossConfig = Get-Content -LiteralPath (Join-Path $patch "oss_config.json") -Raw
		if (-not $ossConfig.Contains("https://updates.example.test/custom/linux-x64")) { throw "Linux 升级配置未包含用户指定的地址：$ossConfig" }
		Assert-OssHistory -Output $output -UpgradeScript (Join-Path $linux "upgrade-linux.ps1") -Parameters @{ RuntimeIdentifier = 'linux-x64' }
	}
	Write-Host "桌面升级地址脚本检查通过。"
} finally {
	$env:CLIENT_PUBLISH_UPGRADE_TYPE = $previousUpgradeType
	$env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION = $previousDescription
	Remove-Item -LiteralPath $root -Recurse -Force
}
