param(
	[ValidateSet("osx-arm64", "osx-x64")]
	[string]$RuntimeIdentifier,
	[string]$CurrentVersion,
	[string]$NextVersion,
	[string]$OssHost,
	[string]$RootDirectory,
	[string]$SourceDirectory = $env:CLIENT_PUBLISH_SOURCE_DIRECTORY,
	[string]$OutputDirectory,
	[string]$SigningIdentity = $env:APPLE_SIGNING_IDENTITY,
	[string]$NotaryKeychainProfile = $env:APPLE_NOTARY_PROFILE,
	[string]$BundleIdentifier = "com.gildata.warrenqf1",
	[ValidateSet("upgrade", "installer", "upgrade-installer")]
	[string]$PackageType = "upgrade-installer",
	[ValidateSet("true", "false")]
	[string]$PublishAot = "true",
	[ValidateSet("", "true", "false")][string]$RefreshOpenClaw = "",
	[string]$PreparedArtifactDirectory,
	[switch]$ResumeFailed,
	[ValidateSet("", "true", "false")][string]$RefreshNodeModules = ""
)

$ErrorActionPreference = "Stop"
$hasSigningIdentity = -not [string]::IsNullOrWhiteSpace($SigningIdentity)
$hasNotaryKeychainProfile = -not [string]::IsNullOrWhiteSpace($NotaryKeychainProfile)
if ($hasSigningIdentity -ne $hasNotaryKeychainProfile) {
	throw "macOS 完整分发要求同时提供 Developer ID 签名身份和 notarytool 钥匙串配置名称；两项都留空时生成未签名测试包。"
}
$publishAotEnabled = $PublishAot -eq "true"
$backupScript = Join-Path (Split-Path -Parent $PSScriptRoot) "backup-staging-release.ps1"
. $backupScript
. (Join-Path (Split-Path -Parent $PSScriptRoot) "publish-root-config.ps1")
$publishScript = Join-Path $PSScriptRoot "publish-mac.ps1"
$upgradeScript = Join-Path $PSScriptRoot "upgrade-mac.ps1"
$packageScript = Join-Path $PSScriptRoot "package-mac.ps1"
$publishParameters = @{}
$upgradeParameters = @{ CurrentVersion = $CurrentVersion; NextVersion = $NextVersion }
$upgradeParameters["BackupStagingRelease"] = $false
$runtimeIdentifierForRoot = $RuntimeIdentifier
if ([string]::IsNullOrWhiteSpace($runtimeIdentifierForRoot)) {
	$machineArchitecture = (& uname -m).Trim()
	if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($machineArchitecture)) {
		$runtimeIdentifierForRoot = switch ($machineArchitecture) { "arm64" { "osx-arm64"; break } "x86_64" { "osx-x64"; break } default { $null } }
	}
}
$scriptsDirectory = Split-Path -Parent $PSScriptRoot
$repoRoot = if ([string]::IsNullOrWhiteSpace($SourceDirectory)) { Split-Path -Parent $scriptsDirectory } else { Split-Path -Parent ([System.IO.Path]::GetFullPath($SourceDirectory)) }
$rootDirectory = if ([string]::IsNullOrWhiteSpace($runtimeIdentifierForRoot)) { throw "无法解析 macOS 运行时标识，无法确定发布根目录。" } else { Resolve-DesktopPublishRootDirectory -RuntimeIdentifier $runtimeIdentifierForRoot -RepositoryRoot $repoRoot -RootDirectory $RootDirectory }
$publishParameters = @{ RootDirectory = $rootDirectory }
$publishParameters.PublishAot = $publishAotEnabled
if ($RefreshOpenClaw -ne "") { $publishParameters.RefreshOpenClaw = $RefreshOpenClaw }
if ($RefreshNodeModules -ne "") { $publishParameters.RefreshNodeModules = $RefreshNodeModules }
if ($PreparedArtifactDirectory) { $publishParameters.PreparedArtifactDirectory = $PreparedArtifactDirectory }
if (-not [string]::IsNullOrWhiteSpace($SourceDirectory)) { $publishParameters.SourceDirectory = $SourceDirectory }
$publishParameters.RootDirectory = $rootDirectory
$upgradeParameters.RootDirectory = $rootDirectory
$packageParameters = @{ BundleIdentifier = $BundleIdentifier }
$packageParameters.RootDirectory = $rootDirectory
if (-not [string]::IsNullOrWhiteSpace($rootDirectory)) {
	$packageParameters.PublishDirectory = Join-Path $rootDirectory "StagingRelease"
}
if (-not [string]::IsNullOrWhiteSpace($RuntimeIdentifier)) {
	$publishParameters.RuntimeIdentifier = $RuntimeIdentifier
	$upgradeParameters.RuntimeIdentifier = $RuntimeIdentifier
	$packageParameters.RuntimeIdentifier = $RuntimeIdentifier
}
if (-not [string]::IsNullOrWhiteSpace($SourceDirectory)) {
	$upgradeParameters["SourceDirectory"] = $SourceDirectory
	$packageParameters["SourceDirectory"] = $SourceDirectory
}
if (-not [string]::IsNullOrWhiteSpace($OssHost)) { $upgradeParameters.OssHost = $OssHost }
if ([string]::IsNullOrWhiteSpace($OutputDirectory)) { $packageParameters.OutputDirectory = Join-Path $rootDirectory "output" } else { $packageParameters.OutputDirectory = $OutputDirectory }
$packageParameters.SigningIdentity = $SigningIdentity
$packageParameters.NotaryKeychainProfile = $NotaryKeychainProfile
if (Test-Path -LiteralPath (Join-Path $rootDirectory "back_$NextVersion")) { throw "备份 back_$NextVersion 已存在，请检查版本号。" }
$resume = $null
if ($hasSigningIdentity -and [IO.Directory]::Exists($rootDirectory)) {
	$pending = @(foreach ($dir in Get-ChildItem -LiteralPath $rootDirectory -Directory -Filter '.mac-notary-*' -Force) {
		if ($dir.Name -cnotmatch '^\.mac-notary-[0-9a-f]{32}$' -or $dir.LinkTarget) { continue }
		$file = Join-Path $dir.FullName 'resume.json'
		if (-not [IO.File]::Exists($file)) { continue }
		$state = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
		if ($state.FileName -ceq "WarrenqF1-$NextVersion-$runtimeIdentifierForRoot.dmg") { $file }
	})
	if ($pending.Count -gt 1) { throw '发现多份同版本公证记录，请核对后单独恢复。' }
	if ($pending.Count -eq 1) {
		if (-not $ResumeFailed) { throw '发现同版本待完成的 DMG 公证。请使用继续公证，避免重复提交。' }
		$resume = $pending[0]
		$state = Get-Content -LiteralPath $resume -Raw | ConvertFrom-Json
		. (Join-Path $scriptsDirectory 'publish-openclaw.ps1')
		if ($state.Profile -cne $NotaryKeychainProfile -or $state.Identity -cne $SigningIdentity -or $state.Bundle -cne $BundleIdentifier -or
			-not $state.StagingHash -or $state.StagingHash -cne (Get-OpenClawTreeHash $packageParameters.PublishDirectory)) {
			throw "原签名配置或暂存内容无法匹配，请核对后使用 package-mac.ps1 -ResumeDmgNotarization 单独恢复：$resume"
		}
		Write-Host '[阶段] 继续上次 DMG 公证'
		$packageParameters.ResumeDmgNotarization = $resume
		$upgradeParameters.ResumeDmgNotarization = $resume
	}
}
if (-not $resume) {
	if ($ResumeFailed) { throw '未找到匹配的 DMG 公证记录，请核对目标版本和架构。' }
	& $publishScript @publishParameters
}
Write-Host '[阶段] 生成 macOS 分发文件'
$upgradeParameters.SigningIdentity = $SigningIdentity
$upgradeParameters.NotaryKeychainProfile = $NotaryKeychainProfile
if ($hasSigningIdentity -and $PackageType -in "upgrade", "upgrade-installer") {
	$upgradeParameters.BundleIdentifier = $BundleIdentifier
	if ($PackageType -eq "upgrade-installer") { $upgradeParameters.InstallerOutputDirectory = $packageParameters.OutputDirectory }
}
if ($PackageType -in "upgrade", "upgrade-installer") { & $upgradeScript @upgradeParameters }
if ($PackageType -eq "installer") {
	$stagingDirectory = Join-Path $rootDirectory "StagingRelease"
	$manifest = [ordered]@{ mainAppName = "WarrenqF1.Desktop"; clientVersion = $NextVersion; appType = "OssClient"; updateAppName = "WarrenqF1.Updater"; updatePath = "update/" }
	[System.IO.File]::WriteAllText((Join-Path $stagingDirectory "generalupdate.manifest.json"), ($manifest | ConvertTo-Json -Compress), [System.Text.UTF8Encoding]::new($false))
}
if ($PackageType -eq "installer" -or ($PackageType -eq "upgrade-installer" -and -not $hasSigningIdentity)) { & $packageScript @packageParameters }
$stagingDirectory = Join-Path $rootDirectory "StagingRelease"
$manifestFile = Join-Path $stagingDirectory "generalupdate.manifest.json"
if (-not (Test-Path -LiteralPath $manifestFile -PathType Leaf)) { throw "未找到升级发布清单：$manifestFile" }
$manifest = Get-Content -LiteralPath $manifestFile -Raw | ConvertFrom-Json -ErrorAction Stop
$clientVersion = ([string]$manifest.clientVersion).Trim()
if ([string]::IsNullOrWhiteSpace($clientVersion)) { throw "升级发布清单未包含有效的 clientVersion：$manifestFile" }
Backup-StagingRelease -StagingDirectory $stagingDirectory -Version $clientVersion
