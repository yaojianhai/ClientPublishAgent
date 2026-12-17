param(
	[Parameter(Mandatory)][string]$SourceDirectory,
	[Parameter(Mandatory)][string]$ArtifactDirectory,
	[ValidateSet('true','false')][string]$RefreshOpenClaw = 'false',
	[ValidateSet('true','false')][string]$RefreshNodeModules = 'false'
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'publish-root-config.ps1')
. (Join-Path $PSScriptRoot 'publish-openclaw.ps1')
Sync-DesktopSource -SourceDirectory $SourceDirectory

# 两个子进程只读取准备好的共享压缩包。
Sync-OpenClawArchives $ArtifactDirectory ($RefreshOpenClaw -eq 'true') ($RefreshNodeModules -eq 'true')
Assert-OpenClawArchives $ArtifactDirectory
