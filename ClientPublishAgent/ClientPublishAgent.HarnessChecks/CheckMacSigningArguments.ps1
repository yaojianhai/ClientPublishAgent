$ErrorActionPreference = 'Stop'
$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'ClientPublishAgent/Scripts/Desktop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('mac-signing-check-' + [guid]::NewGuid().ToString('N'))
$mac = Join-Path $root 'mac-package'
$oldIdentity = $env:APPLE_SIGNING_IDENTITY
$oldProfile = $env:APPLE_NOTARY_PROFILE
New-Item -ItemType Directory -Path $mac -Force | Out-Null
try {
	foreach ($name in @('mac-publish&upgrade&package.ps1', 'mac-upgrade&package.ps1', 'mac-publish&upgrade.ps1')) {
		Copy-Item -LiteralPath (Join-Path $scripts "mac-package/$name") -Destination $mac
	}
	Copy-Item -LiteralPath (Join-Path $scripts 'publish-root-config.ps1') -Destination $root
	# 此用例隔离站点请求，真实入口校验由 CheckDesktopOssHost 覆盖。
	Add-Content -LiteralPath (Join-Path $root 'publish-root-config.ps1') -Value 'function Confirm-DesktopOssHost($src,$rid,$address,$mode) { Resolve-DesktopOssHost $rid $address $mode }'
	Set-Content -LiteralPath (Join-Path $root 'backup-staging-release.ps1') -Value 'function Backup-StagingRelease { param($StagingDirectory, $Version) }'
	Set-Content -LiteralPath (Join-Path $mac 'publish-mac.ps1') -Value 'param($RootDirectory,$RuntimeIdentifier,$PublishAot) New-Item -ItemType Directory -Path (Join-Path $RootDirectory "StagingRelease") -Force | Out-Null'
	Set-Content -LiteralPath (Join-Path $mac 'upgrade-mac.ps1') -Value 'param($CurrentVersion,$NextVersion,$RuntimeIdentifier,$OssHost,$RootDirectory,$BackupStagingRelease,$SigningIdentity,$NotaryKeychainProfile,$BundleIdentifier,$InstallerOutputDirectory) if ($InstallerOutputDirectory) { & (Join-Path $PSScriptRoot "package-mac.ps1") -SigningIdentity $SigningIdentity -NotaryKeychainProfile $NotaryKeychainProfile }'
	Set-Content -LiteralPath (Join-Path $mac 'package-mac.ps1') -Value 'param($BundleIdentifier,$RootDirectory,$PublishDirectory,$RuntimeIdentifier,$OutputDirectory,$SigningIdentity = $env:APPLE_SIGNING_IDENTITY,$NotaryKeychainProfile = $env:APPLE_NOTARY_PROFILE) @{ Identity = $SigningIdentity; Profile = $NotaryKeychainProfile } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $PSScriptRoot "result.json")'
	$env:APPLE_SIGNING_IDENTITY = 'environment identity'
	$env:APPLE_NOTARY_PROFILE = 'environment profile'
	foreach ($entry in @('mac-publish&upgrade&package.ps1', 'mac-upgrade&package.ps1', 'mac-publish&upgrade.ps1')) {
		$parameters = @{ RuntimeIdentifier = 'osx-x64'; CurrentVersion = '1.0.0'; NextVersion = '1.0.1' }
		if ($entry -eq 'mac-publish&upgrade&package.ps1') { $parameters.RootDirectory = Join-Path $root 'output'; $parameters.PackageType = 'installer' }
		foreach ($pair in @(@('',''), @('identity',' '), @('','profile'), @('-', 'profile'))) {
			try {
				& (Join-Path $mac $entry) @parameters -SigningIdentity $pair[0] -NotaryKeychainProfile $pair[1]
				throw "缺少必要配置时仍执行打包：$entry"
			} catch { if ($_.Exception.Message -notlike '*Developer ID Application*notarytool*') { throw } }
		}
		if ($entry -eq 'mac-publish&upgrade.ps1') { continue }
		& (Join-Path $mac $entry) @parameters -SigningIdentity 'explicit identity' -NotaryKeychainProfile 'explicit profile'
		$result = Get-Content -LiteralPath (Join-Path $mac 'result.json') -Raw | ConvertFrom-Json
		if ($result.Identity -cne 'explicit identity' -or $result.Profile -cne 'explicit profile') { throw "未转发签名配置：$entry" }
		& (Join-Path $mac $entry) @parameters
		$result = Get-Content -LiteralPath (Join-Path $mac 'result.json') -Raw | ConvertFrom-Json
		if ($result.Identity -cne 'environment identity' -or $result.Profile -cne 'environment profile') { throw "未保留脚本环境变量默认行为：$entry" }
	}
	Write-Host 'macOS 签名参数传递检查通过。'
} finally {
	$env:APPLE_SIGNING_IDENTITY = $oldIdentity
	$env:APPLE_NOTARY_PROFILE = $oldProfile
	Remove-Item -LiteralPath $root -Recurse -Force
}
