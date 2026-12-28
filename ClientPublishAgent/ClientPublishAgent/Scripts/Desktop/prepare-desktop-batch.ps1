param(
	[Parameter(Mandatory)][string]$SourceDirectory,
	[Parameter(Mandatory)][string]$ArtifactDirectory,
	[ValidateSet('true','false')][string]$RefreshOpenClaw = 'false',
	[ValidateSet('true','false')][string]$RefreshNodeModules = 'false',
	[ValidateSet('Test','Production')][string]$ArtifactEnvironment = 'Test',
	[switch]$Beta
)

$ErrorActionPreference = 'Stop'
# 共享准备在独立进程中执行，尚未加载 Windows 发布配置。
if ([Console]::IsOutputRedirected -and [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
	$OutputEncoding = [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
}
. (Join-Path $PSScriptRoot 'publish-root-config.ps1')
# 两个架构共用同一个基础地址，先在拉取源码和下载依赖前校验。
$platform = if ($IsWindows) { 'win' } elseif ($IsMacOS) { 'osx' } else { 'linux' }
[void](Confirm-DesktopOssHost $SourceDirectory "$platform-x64" '' $Beta)
. (Join-Path $PSScriptRoot 'publish-openclaw.ps1')
Sync-DesktopSource -SourceDirectory $SourceDirectory

# 两个子进程只读取准备好的共享压缩包。
Sync-OpenClawArchives $ArtifactDirectory ($RefreshOpenClaw -eq 'true') ($RefreshNodeModules -eq 'true') $ArtifactEnvironment
Assert-OpenClawArchives $ArtifactDirectory $ArtifactEnvironment
