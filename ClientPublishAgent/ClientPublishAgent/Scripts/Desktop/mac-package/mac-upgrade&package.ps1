param(
	[ValidateSet("osx-arm64", "osx-x64")]
	[string]$RuntimeIdentifier,
	[string]$CurrentVersion,
	[string]$NextVersion,
	[string]$OssHost,
	[string]$OutputDirectory,
	[string]$SigningIdentity = $env:APPLE_SIGNING_IDENTITY,
	[string]$NotaryKeychainProfile = $env:APPLE_NOTARY_PROFILE,
	[string]$BundleIdentifier = "com.gildata.warrenqf1"
)

$ErrorActionPreference = "Stop"
. (Join-Path (Split-Path -Parent $PSScriptRoot) "publish-root-config.ps1")
$hasSigningIdentity = -not [string]::IsNullOrWhiteSpace($SigningIdentity)
$hasNotaryKeychainProfile = -not [string]::IsNullOrWhiteSpace($NotaryKeychainProfile)
if ($hasSigningIdentity -ne $hasNotaryKeychainProfile) {
	throw "macOS 完整分发要求同时提供 Developer ID 签名身份和 notarytool 钥匙串配置名称；两项都留空时生成未签名测试包。"
}
$upgradeScript = Join-Path $PSScriptRoot "upgrade-mac.ps1"
$packageScript = Join-Path $PSScriptRoot "package-mac.ps1"
$upgradeParameters = @{ CurrentVersion = $CurrentVersion; NextVersion = $NextVersion }
$packageParameters = @{ BundleIdentifier = $BundleIdentifier }
if (-not [string]::IsNullOrWhiteSpace($RuntimeIdentifier)) {
	$upgradeParameters.RuntimeIdentifier = $RuntimeIdentifier
	$packageParameters.RuntimeIdentifier = $RuntimeIdentifier
}
if (-not [string]::IsNullOrWhiteSpace($OssHost)) { $upgradeParameters.OssHost = $OssHost }
if (-not [string]::IsNullOrWhiteSpace($OutputDirectory)) { $packageParameters.OutputDirectory = $OutputDirectory }
$packageParameters.SigningIdentity = $SigningIdentity
$packageParameters.NotaryKeychainProfile = $NotaryKeychainProfile
$upgradeParameters.SigningIdentity = $SigningIdentity
$upgradeParameters.NotaryKeychainProfile = $NotaryKeychainProfile
if ($hasSigningIdentity) {
	if (-not $RuntimeIdentifier) {
		$RuntimeIdentifier = switch ((& uname -m).Trim()) { "arm64" { "osx-arm64" } "x86_64" { "osx-x64" } default { throw "无法确定 macOS 运行时标识。" } }
		$upgradeParameters.RuntimeIdentifier = $RuntimeIdentifier
	}
	$scriptsDirectory = Split-Path -Parent $PSScriptRoot
	$repoRoot = if ([string]::IsNullOrWhiteSpace($env:CLIENT_PUBLISH_SOURCE_DIRECTORY)) { Split-Path -Parent $scriptsDirectory } else { Split-Path -Parent ([System.IO.Path]::GetFullPath($env:CLIENT_PUBLISH_SOURCE_DIRECTORY)) }
	$rootDirectory = Resolve-DesktopPublishRootDirectory -RuntimeIdentifier $RuntimeIdentifier -RepositoryRoot $repoRoot
	$upgradeParameters.RootDirectory = $rootDirectory
	$upgradeParameters.BundleIdentifier = $BundleIdentifier
	$upgradeParameters.InstallerOutputDirectory = if ($OutputDirectory) { $OutputDirectory } else { Join-Path $rootDirectory "output" }
	& $upgradeScript @upgradeParameters
	return
}
& $upgradeScript @upgradeParameters
& $packageScript @packageParameters
