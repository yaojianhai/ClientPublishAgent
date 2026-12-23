param(
	[string]$CurrentVersion,
	[string]$NextVersion,
	[string]$OssHost
)

$ErrorActionPreference = "Stop"
& (Join-Path $PSScriptRoot 'upgrade-win-x64.ps1') -CurrentVersion $CurrentVersion -NextVersion $NextVersion -OssHost $OssHost -PackageType 'upgrade-installer'
