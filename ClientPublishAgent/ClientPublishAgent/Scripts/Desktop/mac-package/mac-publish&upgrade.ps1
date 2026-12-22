param(
	[ValidateSet("osx-arm64", "osx-x64")]
	[string]$RuntimeIdentifier,
	[string]$CurrentVersion,
	[string]$NextVersion,
	[string]$OssHost,
	[string]$SigningIdentity = $env:APPLE_SIGNING_IDENTITY,
	[string]$NotaryKeychainProfile = $env:APPLE_NOTARY_PROFILE,
	[ValidateSet("true", "false")]
	[string]$PublishAot = "true"
)

$ErrorActionPreference = "Stop"
. (Join-Path (Split-Path -Parent $PSScriptRoot) "publish-root-config.ps1")
Assert-MacDistributionSettings $SigningIdentity $NotaryKeychainProfile
$publishAotEnabled = $PublishAot -eq "true"
$publishScript = Join-Path $PSScriptRoot "publish-mac.ps1"
$upgradeScript = Join-Path $PSScriptRoot "upgrade-mac.ps1"
$publishParameters = @{ PublishAot = $publishAotEnabled }
$upgradeParameters = @{ SigningIdentity = $SigningIdentity; NotaryKeychainProfile = $NotaryKeychainProfile; CurrentVersion = $CurrentVersion; NextVersion = $NextVersion }
if (-not [string]::IsNullOrWhiteSpace($RuntimeIdentifier)) {
	$publishParameters.RuntimeIdentifier = $RuntimeIdentifier
	$upgradeParameters.RuntimeIdentifier = $RuntimeIdentifier
}
if (-not [string]::IsNullOrWhiteSpace($OssHost)) { $upgradeParameters.OssHost = $OssHost }
& $publishScript @publishParameters
& $upgradeScript @upgradeParameters
