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
Assert-MacDistributionSettings $SigningIdentity $NotaryKeychainProfile
if (-not $RuntimeIdentifier) {
	$RuntimeIdentifier = switch ((& uname -m).Trim()) { "arm64" { "osx-arm64" } "x86_64" { "osx-x64" } default { throw "无法确定 macOS 运行时标识。" } }
}
$scriptsDirectory = Split-Path -Parent $PSScriptRoot
$repoRoot = if ([string]::IsNullOrWhiteSpace($env:CLIENT_PUBLISH_SOURCE_DIRECTORY)) { Split-Path -Parent $scriptsDirectory } else { Split-Path -Parent ([System.IO.Path]::GetFullPath($env:CLIENT_PUBLISH_SOURCE_DIRECTORY)) }
$rootDirectory = Resolve-DesktopPublishRootDirectory -RuntimeIdentifier $RuntimeIdentifier -RepositoryRoot $repoRoot
if (-not $OutputDirectory) { $OutputDirectory = Join-Path $rootDirectory "output" }
$upgradeParameters = @{
	CurrentVersion = $CurrentVersion
	NextVersion = $NextVersion
	RuntimeIdentifier = $RuntimeIdentifier
	RootDirectory = $rootDirectory
	OssHost = $OssHost
	SigningIdentity = $SigningIdentity
	NotaryKeychainProfile = $NotaryKeychainProfile
	BundleIdentifier = $BundleIdentifier
	InstallerOutputDirectory = $OutputDirectory
}
& (Join-Path $PSScriptRoot "upgrade-mac.ps1") @upgradeParameters
