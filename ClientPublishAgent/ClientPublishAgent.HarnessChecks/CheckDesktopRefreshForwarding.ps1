$ErrorActionPreference = 'Stop'
$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'ClientPublishAgent\Scripts\Desktop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('desktop-refresh-' + [guid]::NewGuid().ToString('N'))
$previousOutput = $env:REFRESH_FIXTURE_OUTPUT
$previousUpgradeType = $env:CLIENT_PUBLISH_UPGRADE_TYPE
$previousDescription = $env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION
try {
	$env:CLIENT_PUBLISH_UPGRADE_TYPE = 'optional'
	$env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION = "批量上传研报`n支持对比多家公司"
	$desktop = Join-Path $root 'Desktop'
	. (Join-Path $scripts 'publish-root-config.ps1')
	foreach ($type in '', 'unknown', 'mandatory', 'optional') {
		$env:CLIENT_PUBLISH_UPGRADE_TYPE = $type
		$env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION = " `n "
		$expected = if ($type -in 'mandatory','optional') { '请填写升级内容简介' } else { '请选择强制升级或可选升级' }
		try { Get-DesktopUpgradeMetadata; throw '未拦截无效升级信息。' }
		catch { if (!$_.Exception.Message.Contains($expected)) { throw } }
	}
	$env:CLIENT_PUBLISH_UPGRADE_TYPE = 'optional'
	$env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION = '更新说明'
	$win = Join-Path $desktop 'win-package'
	$mac = Join-Path $desktop 'mac-package'
	$output = Join-Path $root 'output'
	New-Item -ItemType Directory -Force -Path $win, $mac, (Join-Path $output 'StagingRelease') | Out-Null
	$env:REFRESH_FIXTURE_OUTPUT = $output
	Set-Content -LiteralPath (Join-Path $desktop 'backup-staging-release.ps1') -Value 'function Backup-StagingRelease { param($StagingDirectory, $Version) }'
	Copy-Item -LiteralPath (Join-Path $scripts 'publish-root-config.ps1') -Destination $desktop
	# 此用例隔离站点请求，真实入口校验由 CheckDesktopOssHost 覆盖。
	Add-Content -LiteralPath (Join-Path $desktop 'publish-root-config.ps1') -Value 'function Confirm-DesktopOssHost($src,$rid,$address,$mode) { Resolve-DesktopOssHost $rid $address $mode }'
	Set-Content -LiteralPath (Join-Path $win 'publish-config.ps1') -Value 'function Get-WindowsPublishRootDirectory { return $env:REFRESH_FIXTURE_OUTPUT }'
	Set-Content -LiteralPath (Join-Path $win 'release-windows.ps1') -Value 'function Assert-WindowsRelease {}'
	$fakePublish = 'param($RuntimeIdentifier, $RootDirectory, $SourceDirectory, $PublishAot, $RefreshOpenClaw, $RefreshNodeModules, $ArtifactEnvironment) Set-Content -LiteralPath (Join-Path $env:REFRESH_FIXTURE_OUTPUT "arguments.txt") -Value "$RefreshOpenClaw,$RefreshNodeModules,$ArtifactEnvironment"; $global:LASTEXITCODE = 0'
	$fakeUpgrade = 'param($CurrentVersion, $NextVersion, $RootDirectory, $BackupStagingRelease, $RuntimeIdentifier, $OssHost, $SourceDirectory) Set-Content -LiteralPath (Join-Path $env:REFRESH_FIXTURE_OUTPUT "StagingRelease\generalupdate.manifest.json") -Value ''{"clientVersion":"1.0.1"}''; $global:LASTEXITCODE = 0'
	foreach ($platform in @(@{ Dir = $win; Publish = 'publish-win-x64.ps1'; Upgrade = 'upgrade-win-x64.ps1' }, @{ Dir = $mac; Publish = 'publish-mac.ps1'; Upgrade = 'upgrade-mac.ps1' })) {
		Set-Content -LiteralPath (Join-Path $platform.Dir $platform.Publish) -Value $fakePublish
		Set-Content -LiteralPath (Join-Path $platform.Dir $platform.Upgrade) -Value $fakeUpgrade
	}
	foreach ($name in @('publish-upgrade-package-win-x64.ps1')) {
		Copy-Item -LiteralPath (Join-Path $scripts "win-package\$name") -Destination $win
		$args = @('-NoProfile', '-File', (Join-Path $win $name), '-CurrentVersion', '1.0.0', '-NextVersion', '1.0.1', '-RefreshOpenClaw', 'false', '-RefreshNodeModules', 'true', '-ArtifactEnvironment', 'Production')
		if ($name -eq 'publish-upgrade-package-win-x64.ps1') { $args += @('-PackageType', 'upgrade') }
		& (Get-Process -Id $PID).Path @args
		if ($LASTEXITCODE -ne 0 -or (Get-Content -LiteralPath (Join-Path $output 'arguments.txt') -Raw).Trim() -ne 'false,true,Production') { throw "Windows forwarding failed: $name" }
	}
	foreach ($name in @('mac-publish&upgrade&package.ps1')) {
		Copy-Item -LiteralPath (Join-Path $scripts "mac-package\$name") -Destination $mac
		$args = @('-NoProfile', '-File', (Join-Path $mac $name), '-RuntimeIdentifier', 'osx-x64', '-CurrentVersion', '1.0.0', '-NextVersion', '1.0.1', '-RefreshOpenClaw', 'true', '-RefreshNodeModules', 'false', '-ArtifactEnvironment', 'Production', '-SigningIdentity', 'fixture', '-NotaryKeychainProfile', 'fixture')
		if ($name -eq 'mac-publish&upgrade&package.ps1') { $args += @('-RootDirectory', $output, '-PackageType', 'upgrade') }
		& (Get-Process -Id $PID).Path @args
		if ($LASTEXITCODE -ne 0 -or (Get-Content -LiteralPath (Join-Path $output 'arguments.txt') -Raw).Trim() -ne 'true,false,Production') { throw "macOS forwarding failed: $name" }
	}
	# 隔离仅限 Linux 主机的探测和实际编译，执行原始的 Linux 组合入口。
	$linux = Join-Path $desktop 'linux-package'
	[void][IO.Directory]::CreateDirectory($linux)
	$name = 'linux-publish&upgrade&package.ps1'
	Copy-Item -LiteralPath (Join-Path $scripts "linux-package/$name") -Destination $linux
	Set-Content -LiteralPath (Join-Path $linux 'linux-common.ps1') -Value 'function Get-LinuxRuntimeIdentifier($RuntimeIdentifier) { $RuntimeIdentifier }; function Read-LinuxSemanticVersion($Prompt,$Value) { $Value }'
	Set-Content -LiteralPath (Join-Path $linux 'publish-linux.ps1') -Value $fakePublish
	Set-Content -LiteralPath (Join-Path $linux 'upgrade-linux.ps1') -Value $fakeUpgrade
	foreach ($environment in 'Test', 'Production') {
		$arguments = @('-NoProfile','-NonInteractive','-File',(Join-Path $linux $name),'-RuntimeIdentifier','linux-arm64',
			'-RootDirectory',$output,'-PackageType','upgrade','-CurrentVersion','1.0.0','-NextVersion','1.0.1',
			'-RefreshOpenClaw','false','-RefreshNodeModules','false')
		if ($environment -eq 'Production') { $arguments += @('-ArtifactEnvironment','Production') }
		& (Get-Process -Id $PID).Path @arguments
		if ($LASTEXITCODE -ne 0 -or (Get-Content -LiteralPath (Join-Path $output 'arguments.txt') -Raw).Trim() -cne "false,false,$environment") {
			throw "Linux forwarding failed: $environment"
		}
	}
	Write-Host 'Windows, macOS and Linux refresh and environment forwarding checks passed.'
} finally {
	$env:CLIENT_PUBLISH_UPGRADE_TYPE = $previousUpgradeType
	$env:CLIENT_PUBLISH_UPGRADE_DESCRIPTION = $previousDescription
	$env:REFRESH_FIXTURE_OUTPUT = $previousOutput
	if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
