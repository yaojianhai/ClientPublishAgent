param(
	[string]$CurrentVersion,
	[ValidateSet('win-x64','win-arm64')][string]$RuntimeIdentifier = 'win-x64',
	[string]$NextVersion,
	[string]$OssHost,
	[ValidateSet('Test','Production')][string]$ArtifactEnvironment = 'Production',
	[string]$RootDirectory,
	[string]$SourceDirectory = $env:CLIENT_PUBLISH_SOURCE_DIRECTORY,
	[bool]$BackupStagingRelease = $true,
	[ref]$DeferredUpload,
	[ValidateSet("upgrade","upgrade-installer","installer")][string]$PackageType = "upgrade",
	[switch]$Beta
)

$ErrorActionPreference = "Stop"
$configScript = Join-Path $PSScriptRoot "publish-config.ps1"
. $configScript
. (Join-Path (Split-Path -Parent $PSScriptRoot) "publish-root-config.ps1")
if ($PackageType -ne 'installer') { [void](Get-DesktopUpgradeMetadata) }
$OssHost = Resolve-DesktopOssHost -RuntimeIdentifier $RuntimeIdentifier -OssHost $OssHost -Beta $Beta
# 必须与 publish-win-x64.ps1 和安装包脚本使用同一发布根目录。
$rootDirectory = if ([string]::IsNullOrWhiteSpace($RootDirectory)) { Get-WindowsPublishRootDirectory -RuntimeIdentifier $RuntimeIdentifier } else { [System.IO.Path]::GetFullPath($RootDirectory) }
$stagingDirectory = Join-Path $rootDirectory "StagingRelease"
Assert-DesktopPublishRoot $rootDirectory $RuntimeIdentifier -Beta:$Beta
if ($Beta) {
	Assert-BetaSettings $stagingDirectory
	if ($PackageType -ne 'installer' -and [IO.File]::Exists((Join-Path $rootDirectory 'OldRelease/generalupdate.manifest.json'))) {
		Assert-BetaSettings (Join-Path $rootDirectory 'OldRelease')
	}
}
. (Join-Path $PSScriptRoot "release-windows.ps1")

function Read-SemanticVersion {
	param(
		[Parameter(Mandatory)][string]$Prompt,
		[string]$Value
	)

	do {
		if ([string]::IsNullOrWhiteSpace($Value)) { $Value = (Read-Host $Prompt).Trim() } else { $Value = $Value.Trim() }
		if ($Value -match '^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$') { return $Value }
		Write-Warning "版本号格式无效：$Value。请输入 Semantic Versioning 格式，例如 1.2.3。"
		$Value = $null
	} while ($true)
}

$CurrentVersion = Read-SemanticVersion -Prompt "请输入当前版本号" -Value $CurrentVersion
$NextVersion = Read-SemanticVersion -Prompt "请输入下一版本号" -Value $NextVersion
[version]$currentVersionValue = $null
[version]$nextVersionValue = $null
if (-not [version]::TryParse($CurrentVersion, [ref]$currentVersionValue) -or -not [version]::TryParse($NextVersion, [ref]$nextVersionValue)) {
	throw "版本号格式无效。当前版本：$CurrentVersion；下一版本：$NextVersion"
}
if ($nextVersionValue -lt $currentVersionValue) { throw "下一版本号不能小于当前版本号。" }
if (-not (Test-Path -LiteralPath $stagingDirectory -PathType Container)) { throw "未找到暂存发布目录：$stagingDirectory" }
$manifest = [ordered]@{
	mainAppName = "WarrenqF1.Desktop.exe"
	clientVersion = $NextVersion
	appType = "OssClient"
	updateAppName = "WarrenqF1.Updater.exe"
	updatePath = "update/"
}
if ($Beta) { $manifest.channel = 'beta' }
[System.IO.File]::WriteAllText((Join-Path $stagingDirectory "generalupdate.manifest.json"), ($manifest | ConvertTo-Json -Compress), [System.Text.UTF8Encoding]::new($false))

if ($PackageType -ne 'installer') { Assert-DesktopUploadReady $rootDirectory $RuntimeIdentifier }
$generated = $false
Complete-WindowsRelease $rootDirectory $CurrentVersion $NextVersion $PackageType $BackupStagingRelease $OssHost ([ref]$generated) -Beta:$Beta
if ($generated) {
	$installer = if ($PackageType -eq 'upgrade-installer') { @{ Enabled = $true } }
	Publish-DesktopArchive $rootDirectory $RuntimeIdentifier $CurrentVersion $NextVersion $DeferredUpload $installer -Beta:$Beta
}
