param(
	[ValidateSet("osx-arm64", "osx-x64")]
	[string]$RuntimeIdentifier,
	[string]$RootDirectory,
	[string]$SourceDirectory = $env:CLIENT_PUBLISH_SOURCE_DIRECTORY,
	[ValidateSet("true", "false")]
	[string]$PublishAot = "true",
	[ValidateSet("", "true", "false")][string]$RefreshOpenClaw = "",
	[string]$PreparedArtifactDirectory,
	[ValidateSet("", "true", "false")][string]$RefreshNodeModules = "",
	[ValidateSet('Test','Production')][string]$ArtifactEnvironment = 'Test',
	[switch]$Beta
)

$ErrorActionPreference = "Stop"
$publishAotEnabled = $PublishAot -eq "true"
. (Join-Path (Split-Path -Parent $PSScriptRoot) "publish-root-config.ps1")
if ([string]::IsNullOrWhiteSpace($RuntimeIdentifier)) {
	$machineArchitecture = (& uname -m).Trim()
	$RuntimeIdentifier = switch ($machineArchitecture) {
		"arm64" { "osx-arm64"; break }
		"x86_64" { "osx-x64"; break }
		default { throw "不支持的 macOS 处理器架构：$machineArchitecture" }
	}
}
$scriptsDirectory = Split-Path -Parent $PSScriptRoot
$srcDirectory = if ([string]::IsNullOrWhiteSpace($SourceDirectory)) { Join-Path (Split-Path -Parent $scriptsDirectory) "src" } else { [System.IO.Path]::GetFullPath($SourceDirectory) }
$repoRoot = Split-Path -Parent $srcDirectory
if (-not $PreparedArtifactDirectory) { Sync-DesktopSource -SourceDirectory $srcDirectory }
$rootDirectory = if ([string]::IsNullOrWhiteSpace($RootDirectory)) { Resolve-DesktopPublishRootDirectory -RuntimeIdentifier $RuntimeIdentifier -RepositoryRoot $repoRoot } else { $RootDirectory }
if ($Beta) { Assert-BetaPublishRoot $rootDirectory $RuntimeIdentifier }
$publishDirectory = Join-Path $rootDirectory "StagingRelease"
$updaterDirectory = Join-Path $publishDirectory "update"
$engineDirectory = Join-Path $publishDirectory "WarrenqAIEngine"
$launcherDirectory = Join-Path $engineDirectory "Launcher"
$nodeOutputDirectory = Join-Path $engineDirectory "node"
$aiServiceDirectory = Join-Path $engineDirectory "warrenqai"
$desktopProject = Join-Path $srcDirectory "WarrenqF1.Desktop/WarrenqF1.Desktop.csproj"
$updaterProject = Join-Path $srcDirectory "WarrenqF1.Updater/WarrenqF1.Updater.csproj"
$launcherProject = Join-Path $srcDirectory "OpenClaw/WarrenqF1.OpenClawLauncher/WarrenqAILauncher.csproj"
$nodePlatformDirectory = "mac"
$nodeArchitectureDirectory = switch ($RuntimeIdentifier) {
	"osx-arm64" { "arm64"; break }
	"osx-x64" { "x64"; break }
	default { throw "不支持的 macOS 运行时标识：$RuntimeIdentifier" }
}
$nodeSourceDirectory = Join-Path $repoRoot "Dependency/Node/$nodePlatformDirectory/$nodeArchitectureDirectory"
. (Join-Path $scriptsDirectory "publish-openclaw.ps1")
. (Join-Path $scriptsDirectory "copy-office.ps1")

function Publish-Project {
	param([Parameter(Mandatory)][string]$ProjectPath, [Parameter(Mandatory)][string]$OutputDirectory)
	dotnet publish $ProjectPath `
		--configuration Release `
		--runtime $RuntimeIdentifier `
		--self-contained true `
		--artifacts-path (Join-Path $rootDirectory "artifacts") `
		--output $OutputDirectory `
		-p:PublishAot=$publishAotEnabled `
		-p:WarrenqBeta=$($Beta.IsPresent) `
		-p:DebugSymbols=false `
		-p:DebugType=None `
		-p:CopyOutputSymbolsToPublishDirectory=false
	if ($LASTEXITCODE -ne 0) { throw "发布失败：$ProjectPath" }
	foreach ($debugFilePattern in "*.pdb", "*.dbg", "*.dwarf") {
		Get-ChildItem -LiteralPath $OutputDirectory -Filter $debugFilePattern -File -Recurse | Remove-Item -Force
	}
}
function Copy-NodeRuntime {
	if (-not (Test-Path -LiteralPath $nodeSourceDirectory -PathType Container)) { throw "未找到 Node 运行时目录：$nodeSourceDirectory" }
	$nodeSourceExecutable = Join-Path $nodeSourceDirectory "node"
	if (-not (Test-Path -LiteralPath $nodeSourceExecutable -PathType Leaf)) { throw "未找到 Node 可执行文件：$nodeSourceExecutable" }
	$expectedArchitecture = switch ($RuntimeIdentifier) { "osx-arm64" { "arm64"; break } "osx-x64" { "x86_64"; break } }
	$architectures = (& lipo -archs $nodeSourceExecutable).Trim().Split(" ", [System.StringSplitOptions]::RemoveEmptyEntries)
	if ($LASTEXITCODE -ne 0 -or $architectures -notcontains $expectedArchitecture) { throw "Node 可执行文件不支持目标架构 $expectedArchitecture：$nodeSourceExecutable" }
	New-Item -ItemType Directory -Path $nodeOutputDirectory -Force | Out-Null
	Get-ChildItem -LiteralPath $nodeSourceDirectory -Force | Copy-Item -Destination $nodeOutputDirectory -Recurse -Force
	& chmod +x (Join-Path $nodeOutputDirectory "node")
	if ($LASTEXITCODE -ne 0) { throw "无法设置 Node 可执行权限：$nodeOutputDirectory" }
}

Assert-DesktopBuildInputs -Projects @($desktopProject,$updaterProject,$launcherProject) -Node (Join-Path $nodeSourceDirectory 'node') -Root $rootDirectory
$artifactOptions = @{ ArtifactEnvironment = $ArtifactEnvironment }
if ($PreparedArtifactDirectory) {
	Assert-OpenClawArchives $PreparedArtifactDirectory $ArtifactEnvironment
	$artifactOptions.PreparedArtifactDirectory = $PreparedArtifactDirectory
}
if ($RefreshOpenClaw -ne "") { $artifactOptions.RefreshOpenClaw = $RefreshOpenClaw -eq "true" }
if ($RefreshNodeModules -ne "") { $artifactOptions.RefreshNodeModules = $RefreshNodeModules -eq "true" }
if (Test-Path -LiteralPath $publishDirectory) {
	if (-not (Test-Path -LiteralPath $publishDirectory -PathType Container)) { throw "暂存发布路径不是目录：$publishDirectory" }
	Remove-Item -LiteralPath $publishDirectory -Recurse -Force
}
New-Item -ItemType Directory -Path $publishDirectory -Force | Out-Null
Copy-OfficeDependency -RepositoryDirectory $repoRoot -PublishDirectory $publishDirectory
Write-Host '[阶段] 校验并安装共享依赖'
Install-OpenClawRuntime -PublishDirectory $publishDirectory -AiServiceDirectory $aiServiceDirectory -RuntimeIdentifier $RuntimeIdentifier @artifactOptions
Copy-NodeRuntime
Write-Host '[阶段] 编译主程序'
Publish-Project -ProjectPath $desktopProject -OutputDirectory $publishDirectory
Write-Host '[阶段] 编译升级程序'
New-Item -ItemType Directory -Path $updaterDirectory -Force | Out-Null
Publish-Project -ProjectPath $updaterProject -OutputDirectory $updaterDirectory
Write-Host '[阶段] 编译启动器'
New-Item -ItemType Directory -Path $launcherDirectory -Force | Out-Null
Publish-Project -ProjectPath $launcherProject -OutputDirectory $launcherDirectory
Assert-DesktopPublishedFiles $publishDirectory $RuntimeIdentifier
Write-Host "macOS 暂存发布完成：$publishDirectory"
