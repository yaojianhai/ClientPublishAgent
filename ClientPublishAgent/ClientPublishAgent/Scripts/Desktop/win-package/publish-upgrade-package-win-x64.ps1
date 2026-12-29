param(
	[string]$CurrentVersion,
	[string]$NextVersion,
	[string]$OssHost,
	[string]$SourceDirectory = $env:CLIENT_PUBLISH_SOURCE_DIRECTORY,
	[string]$RootDirectory,
	[ValidateSet("win-x64", "win-arm64")]
	[string]$RuntimeIdentifier = "win-x64",
	[ValidateSet("upgrade", "installer", "upgrade-installer")]
	[string]$PackageType = "upgrade-installer",
	[ValidateSet("true", "false")]
	[string]$PublishAot = "true",
	[ValidateSet("", "true", "false")][string]$RefreshOpenClaw = "",
	[string]$PreparedArtifactDirectory,
	[switch]$ResumeFailed,
	[ValidateSet("", "true", "false")][string]$RefreshNodeModules = "",
	[ValidateSet('Test','Production')][string]$ArtifactEnvironment = 'Test',
	[switch]$Beta
)

$ErrorActionPreference = "Stop"
$publishAotEnabled = $PublishAot -eq "true"
$configScript = Join-Path $PSScriptRoot "publish-config.ps1"
. $configScript
$publishScript = Join-Path $PSScriptRoot "publish-win-x64.ps1"
$upgradeScript = Join-Path $PSScriptRoot "upgrade-win-x64.ps1"
. (Join-Path $PSScriptRoot "release-windows.ps1")
if (-not $RootDirectory) { $RootDirectory = Get-WindowsPublishRootDirectory -RuntimeIdentifier $RuntimeIdentifier }
. (Join-Path (Split-Path $PSScriptRoot) 'publish-root-config.ps1')
if ($PackageType -ne 'installer') { [void](Get-DesktopUpgradeMetadata) }
$OssHost = Confirm-DesktopOssHost $SourceDirectory $RuntimeIdentifier $OssHost $Beta
if ($Beta) { $RootDirectory = Get-BetaPublishRoot $RootDirectory $RuntimeIdentifier }
Assert-DesktopPublishRoot $RootDirectory $RuntimeIdentifier -Beta:$Beta
$stagingDirectory = Join-Path $RootDirectory "StagingRelease"

$publishParameters = @{ PublishAot = $publishAotEnabled; RuntimeIdentifier = $RuntimeIdentifier; RootDirectory = $RootDirectory; SourceDirectory = $SourceDirectory }
$publishParameters.ArtifactEnvironment = $ArtifactEnvironment
if ($Beta) { $publishParameters.Beta = $true }
if ($RefreshOpenClaw -ne "") { $publishParameters.RefreshOpenClaw = $RefreshOpenClaw }
if ($RefreshNodeModules -ne "") { $publishParameters.RefreshNodeModules = $RefreshNodeModules }
if ($PreparedArtifactDirectory) { $publishParameters.PreparedArtifactDirectory = $PreparedArtifactDirectory }
[void][IO.Directory]::CreateDirectory($RootDirectory)
try {
	$runLock = [IO.File]::Open((Join-Path $RootDirectory '.package.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
} catch [IO.IOException] { throw "无法锁定输出目录，请检查其他打包任务：$RootDirectory。$_" }
try {
	Write-Host '[阶段] 检查版本和发布目录'
	Assert-WindowsRelease $RootDirectory $CurrentVersion $NextVersion $PackageType $true -Beta:$Beta
	$checkpoint = Join-Path $RootDirectory '.windows-retry.json'
	$reuse = $false
	$options = "$RuntimeIdentifier|$CurrentVersion|$NextVersion|$PublishAot|$PackageType|$SourceDirectory"
	if ($Beta) { $options += '|beta' }
	if ($ResumeFailed -and [IO.File]::Exists($checkpoint) -and $RefreshOpenClaw -ne 'true' -and $RefreshNodeModules -ne 'true') {
		Write-Host '[阶段] 校验上次编译结果'
		$reuse = Test-WindowsRetry $checkpoint $options $SourceDirectory $stagingDirectory $ArtifactEnvironment
	}
	if (-not $reuse) {
		if ([IO.File]::Exists($checkpoint)) { [IO.File]::Delete($checkpoint) }
		& $publishScript @publishParameters
	} else { Write-Host '源码、依赖及暂存文件校验一致，跳过重新编译。' }
	try {
		$upload = $null
		& $upgradeScript -CurrentVersion $CurrentVersion -NextVersion $NextVersion -RuntimeIdentifier $RuntimeIdentifier -RootDirectory $RootDirectory -PackageType $PackageType -OssHost $OssHost -ArtifactEnvironment $ArtifactEnvironment -DeferredUpload ([ref]$upload) -Beta:$Beta -SourceDirectory $SourceDirectory
	} catch {
		$failure = $_
		try { Save-WindowsRetry $checkpoint $options $SourceDirectory $stagingDirectory $ArtifactEnvironment }
		catch { Write-Warning "无法保存重试记录：$_" }
		throw $failure
	}
	if ([IO.File]::Exists($checkpoint)) { Remove-Item -LiteralPath $checkpoint -Force -ErrorAction Continue }
	if ($upload) { & (Join-Path (Split-Path $PSScriptRoot) 'publish-upgrade-archive.ps1') @upload }
} finally { $runLock.Dispose() }
