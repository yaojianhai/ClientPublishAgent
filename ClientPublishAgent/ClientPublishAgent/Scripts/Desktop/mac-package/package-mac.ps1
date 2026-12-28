param(
	[ValidateSet("osx-arm64", "osx-x64")]
	[string]$RuntimeIdentifier,
	[string]$RootDirectory,

	[string]$PublishDirectory,

	[string]$OutputDirectory,

	[string]$SourceDirectory = $env:CLIENT_PUBLISH_SOURCE_DIRECTORY,

	[string]$SigningIdentity = $env:APPLE_SIGNING_IDENTITY,

	[string]$NotaryKeychainProfile = $env:APPLE_NOTARY_PROFILE,

	[string]$BundleIdentifier = "com.gildata.warrenqf1",

	[string]$ResumeDmgNotarization,

	[switch]$RetryDmgSubmission,
	[ValidateSet('Test','Production')][string]$ArtifactEnvironment = 'Test',
	[switch]$Beta
)

$ErrorActionPreference = "Stop"
. (Join-Path (Split-Path -Parent $PSScriptRoot) "publish-root-config.ps1")
. (Join-Path $PSScriptRoot "mac-office-resources.ps1")
. (Join-Path $PSScriptRoot "mac-finder-layout.ps1")
. (Join-Path $PSScriptRoot "mac-dmg-notary-resume.ps1")

function Test-RequiredCommand {
	param(
		[Parameter(Mandatory)]
		[string]$Name
	)

	if ($null -eq (Get-Command $Name -ErrorAction SilentlyContinue)) {
		throw "未找到 macOS 打包所需命令：$Name"
	}
}

function Start-MacNotarySubmission {
	param(
		[Parameter(Mandatory)]
		[string]$Path,

		[Parameter(Mandatory)]
		[string]$Description,
		[string]$Profile = $NotaryKeychainProfile
	)

	$PSNativeCommandUseErrorActionPreference = $false
	$submitArguments = @('notarytool', 'submit', $Path, '--keychain-profile', $Profile, '--output-format', 'json')
	if ($env:APPLE_NOTARY_S3_ACCELERATION -eq '1') {
		Write-Host "提交 $Description 到 Apple 公证服务（使用 S3 加速上传端点）。"
	} else {
		$submitArguments += '--no-s3-acceleration'
		Write-Host "提交 $Description 到 Apple 公证服务（使用非加速上传端点）。"
	}
	$output = & xcrun @submitArguments 2>&1
	$exitCode = $LASTEXITCODE
	$outputText = ($output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
	if (-not [string]::IsNullOrWhiteSpace($outputText)) {
		Write-Host $outputText
	}
	if ($exitCode -ne 0) {
		if ($outputText -match 'HTTPClientError\.connectTimeout') {
			throw "Apple 公证连接超时：$Description。提交状态不确定，请先使用 xcrun notarytool history --keychain-profile '<公证配置名称>' 查看提交记录，不要自动重复提交；公证及票据装订验证完成前不要分发安装包。可检查网络或在确认后尝试切换 S3 上传端点。"
		}
		if ($exitCode -eq 138) {
			throw "Apple 公证提交失败（退出代码：138）：$Description。notarytool 可能异常退出（SIGBUS）。请检查 macOS 控制台中的 notarytool 崩溃报告和 xcrun notarytool --version；提交状态仍需通过 history 确认。"
		}
		throw "Apple 公证提交失败（退出代码：$exitCode）：$Description。提交状态可能不确定，请检查 notarytool history 后再重试。"
	}

	try {
		$submission = ConvertFrom-Json -InputObject $outputText -ErrorAction Stop
		$id = [string]$submission.id
		if ($id -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') { throw '缺少有效提交 ID' }
	}
	catch {
		throw "无法解析 Apple 公证结果：$Description。提交状态不确定，请检查 notarytool history。原始输出：$outputText"
	}
	return $id
}

function Wait-MacNotarySubmission {
	param(
		[Parameter(Mandatory)][guid]$Id,
		[Parameter(Mandatory)][string]$Description,
		[string]$Profile = $NotaryKeychainProfile
	)

	$PSNativeCommandUseErrorActionPreference = $false
	Write-Host "已提交 $Description，提交 ID：$id；等待 Apple 公证结果。"
	for ($attempt = 1; $attempt -le 5; $attempt++) {
		$output = & xcrun notarytool wait ($Id.ToString('D')) --keychain-profile $Profile --timeout '1800' --output-format json 2>&1
		$exitCode = $LASTEXITCODE
		$outputText = ($output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
		if ($exitCode -eq 0) { break }
		Write-Host $outputText
		if (($exitCode -ne 138 -and $outputText -notmatch '(?i)HTTPClientError\.(connectTimeout|readTimeout|writeTimeout|remoteConnectionClosed)|connection (reset|refused|closed|timed out)|request timed out|network connection (was )?lost|temporarily unavailable|\b(502|503|504)\b') -or $attempt -eq 5) {
			throw "Apple 公证等待失败：$Description，提交 ID：$id。请使用 xcrun notarytool wait $id --keychain-profile '<公证配置名称>' 查询；不要重复提交或分发未验证的安装包。"
		}
		Write-Host "公证查询中断，稍后重新查询同一提交（$attempt/5）。"
		Start-Sleep -Seconds (15 * $attempt)
	}
	try { $result = ConvertFrom-Json -InputObject $outputText -ErrorAction Stop }
	catch { throw "无法解析 Apple 公证结果：$Description，提交 ID：$id。原始输出：$outputText" }
	if ($result.id -and [string]$result.id -ne $id.ToString('D')) {
		throw "Apple 公证结果的提交 ID 不匹配：期望 $id，收到 $($result.id)。请核查公证状态，勿分发安装包。"
	}
	if ($result.status -eq "In Progress") {
		throw "Apple 仍在处理 $Description 公证，提交 ID：$id。请稍后继续查询。"
	}
	if ($result.status -ne "Accepted") {
		try {
			$log = & xcrun notarytool log ($Id.ToString('D')) --keychain-profile $Profile 2>&1
			if ($LASTEXITCODE -ne 0) { throw "notarytool log 退出代码 $LASTEXITCODE" }
			$report = ConvertFrom-Json -InputObject ($log -join [Environment]::NewLine) -ErrorAction Stop
			foreach ($issue in $report.issues) {
				Write-Host "Apple 公证 [$($issue.severity)] $($issue.path) ($($issue.architecture))：$($issue.message)"
			}
		}
		catch { Write-Host "读取 Apple 公证日志失败：$_" }
		throw "Apple 未接受 $Description 公证，状态：$($result.status)。可用 xcrun notarytool log $id --keychain-profile `"$Profile`" 查询详情。"
	}
	Write-Host "Apple 已接受 $Description 公证（提交 ID：$id）。"
}

function Submit-ForNotarization {
	param(
		[Parameter(Mandatory)][string]$Path,
		[Parameter(Mandatory)][string]$Description
	)
	$id = Start-MacNotarySubmission -Path $Path -Description $Description
	Wait-MacNotarySubmission -Id $id -Description $Description
}

function Invoke-StapleWithRetry {
	param([Parameter(Mandatory)][string]$Path)
	for ($attempt = 1; $attempt -le 5; $attempt++) {
		$output = & xcrun stapler staple $Path 2>&1
		$exitCode = $LASTEXITCODE
		$outputText = ($output | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
		if ($outputText) { Write-Host $outputText }
		if ($exitCode -eq 0) { return }
		if ($attempt -eq 5) { throw "票据装订失败（退出代码：$exitCode）：$Path。请检查网络和上述错误，勿分发未经验证的安装包。" }
		Write-Host "票据装订失败，稍后重试（$attempt/5）。"
		Start-Sleep -Seconds (15 * $attempt)
	}
}

function Invoke-NativeCommand {
	param(
		[Parameter(Mandatory)]
		[string]$Name,

		[Parameter(Mandatory)]
		[string[]]$Arguments
	)

	& $Name @Arguments
	if ($LASTEXITCODE -ne 0) {
		throw "命令执行失败：$Name（退出代码：$LASTEXITCODE）"
	}
}

function Sign-OwnMacCode {
	param(
		[Parameter(Mandatory)][string]$MacOsDirectory,
		[Parameter(Mandatory)][string]$AppBundle,
		[Parameter(Mandatory)][string]$Identity,
		[Parameter(Mandatory)][string]$Architecture
	)
	$updater = Join-Path $MacOsDirectory 'update/WarrenqF1.Updater'
	$launcher = Join-Path $MacOsDirectory 'WarrenqAIEngine/Launcher/WarrenqAILauncher'
	$rid = if ($Architecture -eq 'arm64') { 'osx-arm64' } else { 'osx-x64' }
	$tools = @($updater, $launcher)
	$resources = Join-Path $AppBundle 'Contents/Resources'
	if (Test-Path -LiteralPath $resources -PathType Container) {
		foreach ($addin in Get-ChildItem -LiteralPath $resources -Directory -Force) {
			if ($addin.Name -ne 'Addin') { continue }
			$officeHost = Join-Path $addin.FullName "Office/host/$rid/WarrenQ.Office.Host"
			if (Test-Path -LiteralPath $officeHost -PathType Leaf) {
				Set-ExecutablePermission -Path $officeHost
				$tools += $officeHost
			}
		}
	}
	foreach ($executable in $tools) {
		Invoke-NativeCommand -Name 'codesign' -Arguments @('--force', '--options', 'runtime', '--timestamp', '--sign', $Identity, $executable)
		Invoke-NativeCommand -Name 'codesign' -Arguments @('--verify', '--strict', $executable)
	}
	$teamIdentifier = Get-MacSigningTeamId -Path $updater -Architecture $Architecture
	Initialize-MacBundledNativeSignatures -AppBundle $AppBundle -MacOsDirectory $MacOsDirectory -Identity $Identity -TeamIdentifier $teamIdentifier
	Invoke-NativeCommand -Name 'codesign' -Arguments @('--force', '--options', 'runtime', '--timestamp', '--entitlements', (Join-Path $PSScriptRoot 'microphone.entitlements'), '--sign', $Identity, $AppBundle)
}

function Get-MacSigningTeamId {
	param(
		[Parameter(Mandatory)][string]$Path,
		[Parameter(Mandatory)][string]$Architecture
	)

	$PSNativeCommandUseErrorActionPreference = $false
	$display = & codesign --display --verbose=4 --architecture $Architecture $Path 2>&1
	$exitCode = $LASTEXITCODE
	$team = [regex]::Match(($display -join [Environment]::NewLine), '(?m)^TeamIdentifier=([A-Z0-9]{10})\r?$')
	if ($exitCode -ne 0 -or -not $team.Success) {
		throw "无法确定本次 Developer ID 签名的 Team ID：$Path"
	}
	return $team.Groups[1].Value
}

function Get-MacSupplementalSigningMode {
	param([Parameter(Mandatory)][string]$Path)

	$PSNativeCommandUseErrorActionPreference = $false
	$archOutput = & lipo -archs $Path 2>&1
	if ($LASTEXITCODE -ne 0) { throw "无法识别 Mach-O 架构：$($archOutput -join '; ')" }
	$architectures = ($archOutput -join ' ').Trim() -split '\s+'
	if (-not $architectures[0]) { throw '未找到 Mach-O 架构。' }

	$replaceAdHoc = $false
	foreach ($architecture in $architectures) {
		$display = & codesign --display --verbose=4 --architecture $architecture $Path 2>&1
		$displayExit = $LASTEXITCODE
		$details = $display -join [Environment]::NewLine
		if ($displayExit -ne 0 -and $details -match '(?m)(?:^|: )code object is not signed at all\r?$') { continue }
		if ($displayExit -ne 0 -or $details -notmatch '(?m)^Signature=adhoc\s*$' -or $details -match '(?m)^Authority=') {
			throw "无法确认 $architecture 为未签名或临时签名，保留现有签名。"
		}

		$verification = & codesign --verify --strict --architecture $architecture $Path 2>&1
		if ($LASTEXITCODE -ne 0) {
			throw "$architecture 临时签名完整性检查失败：$($verification -join '; ')"
		}
		$replaceAdHoc = $true
	}

	if ($replaceAdHoc) { return 'ReplaceAdHoc' }
	return 'SignUnsigned'
}

function Initialize-MacBundledNativeSignatures {
	param(
		[Parameter(Mandatory)][string]$AppBundle,
		[Parameter(Mandatory)][string]$MacOsDirectory,
		[Parameter(Mandatory)][string]$Identity,
		[Parameter(Mandatory)][ValidatePattern('^[A-Z0-9]{10}$')][string]$TeamIdentifier
	)
	$PSNativeCommandUseErrorActionPreference = $false
	$nodeExecutable = Join-Path $MacOsDirectory 'WarrenqAIEngine/node/node'
	$sevenZipExecutable = Join-Path $MacOsDirectory 'WarrenqAIEngine/7zz'
	$deltaTool = Join-Path $MacOsDirectory 'update/BinaryDelta'
	$thirdPartyTools = @(
		$sevenZipExecutable
		$nodeExecutable
		if (Test-Path -LiteralPath $deltaTool -PathType Leaf) { $deltaTool }
	)
	$nativeFiles = @(
		$thirdPartyTools
		foreach ($library in Get-ChildItem -LiteralPath (Join-Path $AppBundle 'Contents') -File -Recurse -Force) {
			if ($library.Extension -notin @('.dylib', '.so', '.node')) { continue }
			if ($library.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
			if ($library.Extension -ne '.dylib') {
				$fileType = & file -b -- $library.FullName
				if ($LASTEXITCODE -ne 0) { throw "无法识别原生组件类型：$($library.FullName)" }
				if (($fileType -join ' ') -notmatch '^Mach-O') { continue }
			}
			$library.FullName
		}
	)

	$developerId = 'anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
	$distributionRequirement = "anchor apple or ($developerId)"
	$inProcessRequirement = "anchor apple or ($developerId and certificate leaf[subject.OU] = `"$TeamIdentifier`")"
	$avaloniaLibraries = @('libAvaloniaNative.dylib', 'libSkiaSharp.dylib', 'libHarfBuzzSharp.dylib')
	$desktopLibraries = $avaloniaLibraries + @('libonigwrap.dylib', 'libpdfium.dylib')
	$signingCandidates = [Collections.Generic.List[object]]::new()
	$failures = @(
		foreach ($file in $nativeFiles) {
			$relativePath = [IO.Path]::GetRelativePath($AppBundle, $file)
			$libraryDirectory = [IO.Path]::GetDirectoryName($relativePath).Replace('\', '/') -creplace '/runtimes/osx(?:-x64|-arm64)?/native$', ''
			$libraryName = [IO.Path]::GetFileName($file)
			$inProcess = ($libraryDirectory -ceq 'Contents/MacOS' -and $libraryName -cin $desktopLibraries) -or
				($libraryDirectory -ceq 'Contents/MacOS/update' -and $libraryName -cin $avaloniaLibraries)
			$requirement = if ($inProcess) { $inProcessRequirement } else { $distributionRequirement }
			$diagnostic = & codesign --verify --strict --all-architectures -R "=$requirement" $file 2>&1
			if ($LASTEXITCODE -eq 0) { continue }
			$details = ($diagnostic | ForEach-Object { ([string]$_).Replace($file + ': ', '') }) -join '; '
			if ($file -eq $nodeExecutable -or $file.EndsWith('.node', [StringComparison]::OrdinalIgnoreCase)) {
				"${relativePath}：保留 Node 原签名，请提供可用于分发的版本。$details"
				continue
			}

			try {
				$validVendorSignature = $false
				if ($inProcess) {
					& codesign --verify --strict --all-architectures -R "=$distributionRequirement" $file *> $null
					$validVendorSignature = $LASTEXITCODE -eq 0
				}
				$mode = if ($validVendorSignature) { 'ReplaceVendor' } else { Get-MacSupplementalSigningMode -Path $file }
				$signingCandidates.Add([pscustomobject]@{ Path = $file; RelativePath = $relativePath; Mode = $mode; Requirement = $requirement })
			}
			catch {
				"${relativePath}：$($_.Exception.Message) $details"
			}
		}
	)
	if ($failures.Count -gt 0) {
		throw ("第三方原生组件签名检查失败（{0} 项），已停止打包。请提供可用于 macOS 分发的依赖。{1}- {2}" -f
			$failures.Count, [Environment]::NewLine, ($failures -join ([Environment]::NewLine + '- ')))
	}

	foreach ($candidate in $signingCandidates) {
		if ($candidate.Mode -eq 'ReplaceVendor') {
			Write-Host "使用主程序 Team ID $TeamIdentifier 签名进程内动态库：$($candidate.RelativePath)"
		}
		else { Write-Host "补签 macOS 原生组件：$($candidate.RelativePath)" }
		$arguments = @('--timestamp', '--sign', $Identity)
		if ($candidate.Mode -ne 'SignUnsigned') { $arguments += '--force' }
		if ($candidate.Mode -eq 'ReplaceVendor') { $arguments += '--preserve-metadata=identifier' }
		if ($candidate.Path -in @($sevenZipExecutable, $deltaTool)) { $arguments += @('--options', 'runtime') }
		$arguments += $candidate.Path
		Invoke-NativeCommand -Name 'codesign' -Arguments $arguments
		Invoke-NativeCommand -Name 'codesign' -Arguments @('--verify', '--strict', '--all-architectures', '-R', "=$($candidate.Requirement)", $candidate.Path)
	}
}

function Set-ExecutablePermission {
	param(
		[Parameter(Mandatory)]
		[string]$Path
	)

	if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
		throw "未找到应用程序可执行文件：$Path"
	}

	Invoke-NativeCommand -Name "chmod" -Arguments @("+x", $Path)
}

if (-not $IsMacOS) {
	throw "package-mac.ps1 必须在 macOS 上通过 PowerShell 运行。"
}

if ($ResumeDmgNotarization) {
	foreach ($command in 'codesign', 'xcrun', 'ln') { Test-RequiredCommand -Name $command }
	Write-Host '[阶段] 等待 DMG 公证'
	Complete-MacDmgNotarization -CheckpointPath $ResumeDmgNotarization -OutputDirectory $OutputDirectory -RetrySubmission:$RetryDmgSubmission
	return
}
if ($RetryDmgSubmission) { throw '-RetryDmgSubmission 只能与 -ResumeDmgNotarization 一起使用。' }

Assert-MacDistributionSettings $SigningIdentity $NotaryKeychainProfile
foreach ($command in "uname", "chmod", "hdiutil", "lipo", "xattr", "ln", "SetFile", "ditto", "xcrun", "codesign", "file", "tiffutil") {
	Test-RequiredCommand -Name $command
}

if ([string]::IsNullOrWhiteSpace($RuntimeIdentifier)) {
	$machineArchitecture = (& uname -m).Trim()
	$RuntimeIdentifier = switch ($machineArchitecture) {
		"arm64" { "osx-arm64"; break }
		"x86_64" { "osx-x64"; break }
		default { throw "不支持的 macOS 处理器架构：$machineArchitecture" }
	}
}

$scriptsDirectory = Split-Path -Parent $PSScriptRoot
$repoRoot = if ([string]::IsNullOrWhiteSpace($SourceDirectory)) { Split-Path -Parent $scriptsDirectory } else { Split-Path -Parent ([System.IO.Path]::GetFullPath($SourceDirectory)) }
$RootDirectory = if ([string]::IsNullOrWhiteSpace($RootDirectory)) { Resolve-DesktopPublishRootDirectory -RuntimeIdentifier $RuntimeIdentifier -RepositoryRoot $repoRoot } else { $RootDirectory }

$finderLayout = Join-Path $PSScriptRoot "finder-layout.dsstore"
$finderBackground = Join-Path $PSScriptRoot "finder-background.png"
$finderBackgroundRetina = Join-Path $PSScriptRoot "finder-background@2x.png"
$backgroundName = ".background.tiff"
$finderLayoutSource = Join-Path $PSScriptRoot "set-finder-background.c"

$usingDefaultPublishDirectory = [string]::IsNullOrWhiteSpace($PublishDirectory)
if ([string]::IsNullOrWhiteSpace($PublishDirectory)) {
	$PublishDirectory = Join-Path $RootDirectory "StagingRelease"
}
if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
	$OutputDirectory = Join-Path $RootDirectory "output"
}

if (-not (Test-Path -LiteralPath $PublishDirectory -PathType Container)) {
	if ($usingDefaultPublishDirectory) {
		throw "未找到暂存发布目录：$PublishDirectory。请先执行 ./publish-mac.ps1，或执行 ./mac-publish&upgrade&package.ps1 完成发布、升级包和安装包流程。"
	}
	throw "未找到 macOS 发布目录：$PublishDirectory"
}
Assert-DesktopPublishRoot $RootDirectory $RuntimeIdentifier -Beta:$Beta -Archive
Assert-DesktopReleaseChannel $PublishDirectory -Beta:$Beta
if ($Beta) { $iconFile = Join-Path $PublishDirectory "warrenq.icns" }
else { $iconFile = Join-Path $PSScriptRoot "warrenq.icns" }
if (-not (Test-Path -LiteralPath $iconFile -PathType Leaf)) {
	throw "未找到 macOS 应用图标：$iconFile"
}

foreach ($asset in @($finderLayout, $finderBackground, $finderBackgroundRetina, $finderLayoutSource)) {
	if (-not (Test-Path -LiteralPath $asset -PathType Leaf)) {
		throw "未找到 DMG 安装窗口资源：$asset"
	}
}

Assert-FinderBackground $finderBackground 1
Assert-FinderBackground $finderBackgroundRetina 2
$mainExecutableName = "WarrenqF1.Desktop"
$applicationName = "Warrenq F1"
$dmgPrefix = "WarrenqF1"
if ($Beta) {
	Assert-BetaSettings $PublishDirectory
	$BundleIdentifier = "com.gildata.warrenqf1.beta"
	$applicationName = "Warrenq F1 beta"
	$dmgPrefix = "WarrenqF1-beta"
}
$mainExecutable = Join-Path $PublishDirectory $mainExecutableName
if (-not (Test-Path -LiteralPath $mainExecutable -PathType Leaf)) {
	throw "发布目录中未找到主程序：$mainExecutable"
}

$manifestFile = Join-Path $PublishDirectory "generalupdate.manifest.json"
if (-not (Test-Path -LiteralPath $manifestFile -PathType Leaf)) {
	throw "未找到发布清单：$manifestFile"
}
$publishedManifest = Get-Content -LiteralPath $manifestFile -Raw | ConvertFrom-Json -ErrorAction Stop
$clientVersionProperty = $publishedManifest.PSObject.Properties["clientVersion"]
if ($null -eq $clientVersionProperty -or [string]::IsNullOrWhiteSpace([string]$clientVersionProperty.Value)) {
	throw "发布清单未包含有效的 clientVersion：$manifestFile"
}
$Version = ([string]$clientVersionProperty.Value).Trim()

$expectedArchitecture = switch ($RuntimeIdentifier) {
	"osx-arm64" { "arm64"; break }
	"osx-x64" { "x86_64"; break }
}
$architectures = (& lipo -archs $mainExecutable).Trim().Split(' ', [System.StringSplitOptions]::RemoveEmptyEntries)
if ($LASTEXITCODE -ne 0 -or $architectures -notcontains $expectedArchitecture) {
	throw "主程序不支持目标架构 $expectedArchitecture：$mainExecutable"
}

New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$stagingDirectory = Join-Path $OutputDirectory (".mac-package-" + [guid]::NewGuid().ToString("N"))
$appBundle = Join-Path $stagingDirectory "$applicationName.app"
$macOsDirectory = Join-Path $appBundle "Contents/MacOS"
$resourcesDirectory = Join-Path $appBundle "Contents/Resources"
$dmgContentsDirectory = Join-Path $stagingDirectory "dmg-contents"
$dmgFile = Join-Path $OutputDirectory ("$dmgPrefix-$Version-$RuntimeIdentifier.dmg")
$pendingDmgFile = Join-Path $stagingDirectory ("$dmgPrefix-$Version-$RuntimeIdentifier.dmg")
$writableDmgFile = Join-Path $stagingDirectory "WarrenqF1.rw.dmg"
$mountPoint = Join-Path $stagingDirectory "mount"
$dmgAttached = $false

try {
	New-Item -ItemType Directory -Path $macOsDirectory, $resourcesDirectory, $dmgContentsDirectory -Force | Out-Null
	$finderLayoutTool = Join-Path $stagingDirectory "set-finder-background"
	$bundleLayout = Join-Path $stagingDirectory "bundle-layout.dsstore"
	New-MacFinderLayout -Template $finderLayout -BundleName ([IO.Path]::GetFileName($appBundle)) -Destination $bundleLayout
	# 两档背景共用同一逻辑尺寸，Finder 可按显示器像素密度选择。
	$backgroundPath = Join-Path $dmgContentsDirectory $backgroundName
	Invoke-NativeCommand -Name "tiffutil" -Arguments @("-cathidpicheck", $finderBackground, $finderBackgroundRetina, "-out", $backgroundPath)
	if (!(Test-Path -LiteralPath $backgroundPath -PathType Leaf) -or (Get-Item -LiteralPath $backgroundPath -Force).Length -eq 0) {
		throw "未生成 DMG 高清背景：$backgroundPath"
	}
	Invoke-NativeCommand -Name "xcrun" -Arguments @("clang", "-Wno-deprecated-declarations", $finderLayoutSource, "-framework", "CoreServices", "-framework", "CoreFoundation", "-o", $finderLayoutTool)
	Get-ChildItem -LiteralPath $PublishDirectory -Force |
		Copy-Item -Destination $macOsDirectory -Recurse -Force
	Move-MacOfficeResources -MacOsDirectory $macOsDirectory -ResourcesDirectory $resourcesDirectory
	Move-MacAiResources -MacOsDirectory $macOsDirectory -ResourcesDirectory $resourcesDirectory
	Move-MacPublishedResources -MacOsDirectory $macOsDirectory -ResourcesDirectory $resourcesDirectory
	$deltaToolPath = Initialize-MacBinaryDeltaTool
	if ($deltaToolPath) {
		$tool = (Get-Item -LiteralPath $deltaToolPath -ErrorAction Stop).FullName
		$license = $env:MAC_BINARY_DELTA_LICENSE
		if ([string]::IsNullOrWhiteSpace($license)) {
			$license = Join-Path (Split-Path -Parent (Split-Path -Parent $tool)) 'LICENSE'
		}
		if (-not (Test-Path -LiteralPath $license -PathType Leaf)) {
			throw '找不到 BinaryDelta 的许可证文件，请设置 MAC_BINARY_DELTA_LICENSE。'
		}
		$architectures = (& lipo -archs $tool).Trim() -split '\s+'
		if ($LASTEXITCODE -ne 0 -or $architectures -notcontains $expectedArchitecture) {
			throw "BinaryDelta 不支持目标架构 $expectedArchitecture：$tool"
		}
		$bundledTool = Join-Path $macOsDirectory 'update/BinaryDelta'
		Copy-Item -LiteralPath $tool -Destination $bundledTool
		Set-ExecutablePermission -Path $bundledTool
		Copy-Item -LiteralPath $license -Destination (Join-Path $resourcesDirectory 'BinaryDelta-LICENSE.txt')
	}
	Copy-Item -LiteralPath $iconFile -Destination (Join-Path $resourcesDirectory "warrenq.icns") -Force

	$infoPlist = @"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>zh_CN</string>
	<key>CFBundleDisplayName</key>
	<string>$applicationName</string>
	<key>CFBundleExecutable</key>
	<string>$mainExecutableName</string>
	<key>CFBundleIconFile</key>
	<string>warrenq.icns</string>
	<key>CFBundleIdentifier</key>
	<string>$BundleIdentifier</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$applicationName</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>$Version</string>
	<key>CFBundleVersion</key>
	<string>$Version</string>
	<key>LSMinimumSystemVersion</key>
	<string>12.0</string>
	<key>NSMicrophoneUsageDescription</key>
	<string>小Q助手需要使用麦克风，将您的语音转换为输入内容。</string>
	<key>NSAppTransportSecurity</key>
	<dict>
		<key>NSAllowsArbitraryLoadsInWebContent</key>
		<true/>
	</dict>
	<key>NSHighResolutionCapable</key>
	<true/>
</dict>
</plist>
"@
	[System.IO.File]::WriteAllText(
		(Join-Path $appBundle "Contents/Info.plist"),
		$infoPlist,
		[System.Text.UTF8Encoding]::new($false))

	foreach ($relativeExecutablePath in @(
		$mainExecutableName,
		"update/WarrenqF1.Updater",
		"WarrenqAIEngine/Launcher/WarrenqAILauncher",
		"WarrenqAIEngine/7zz",
		"WarrenqAIEngine/node/node"
	)) {
		Set-ExecutablePermission -Path (Join-Path $macOsDirectory $relativeExecutablePath)
	}

	Invoke-NativeCommand -Name "xattr" -Arguments @("-cr", $appBundle)

	Write-Host '[阶段] 签名 macOS 应用'
	Write-Host "使用 Developer ID 身份签名 macOS 应用：$SigningIdentity"
	Sign-OwnMacCode -MacOsDirectory $macOsDirectory -AppBundle $appBundle -Identity $SigningIdentity -Architecture $expectedArchitecture
	Invoke-NativeCommand -Name "codesign" -Arguments @("--verify", "--deep", "--strict", $appBundle)

	# 深度验证不会覆盖 Resources 下作为普通资源封装的辅助程序。
	foreach ($item in Get-ChildItem -LiteralPath $appBundle -File -Recurse -Force) {
		if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
		if (-not (Test-MacMachOFile -Path $item.FullName)) { continue }
		$type = & file -b -- $item.FullName
		if ($LASTEXITCODE -ne 0) { throw "无法识别文件类型：$($item.FullName)" }
		if (($type -join ' ') -notmatch 'Mach-O.*executable') { continue }
		$requirement = 'anchor apple or (anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists)'
		Write-Host "检查可执行文件分发签名：$($item.FullName)"
		Invoke-NativeCommand -Name 'codesign' -Arguments @('--verify', '--strict', '--all-architectures', '-R', "=$requirement", $item.FullName)
	}

	$notarizationArchive = Join-Path $stagingDirectory "${applicationName}-notarization.zip"
	Invoke-NativeCommand -Name "ditto" -Arguments @("-c", "-k", "--keepParent", $appBundle, $notarizationArchive)
	Submit-ForNotarization -Path $notarizationArchive -Description "macOS 应用"
	Invoke-StapleWithRetry -Path $appBundle
	Invoke-NativeCommand -Name "xcrun" -Arguments @("stapler", "validate", $appBundle)
	Invoke-NativeCommand -Name "codesign" -Arguments @("--verify", "--deep", "--strict", $appBundle)

	Invoke-NativeCommand -Name "ditto" -Arguments @($appBundle, (Join-Path $dmgContentsDirectory "$applicationName.app"))
	Invoke-NativeCommand -Name "ln" -Arguments @("-s", "/Applications", (Join-Path $dmgContentsDirectory "Applications"))
	Copy-Item -LiteralPath $iconFile -Destination (Join-Path $dmgContentsDirectory ".VolumeIcon.icns") -Force

	Write-Host '[阶段] 创建 DMG'
	Invoke-NativeCommand -Name "hdiutil" -Arguments @("create", "-volname", "安装 $applicationName", "-srcfolder", $dmgContentsDirectory, "-ov", "-format", "UDRW", $writableDmgFile)
	New-Item -ItemType Directory -Path $mountPoint -Force | Out-Null
	try {
		Invoke-NativeCommand -Name "hdiutil" -Arguments @("attach", "-nobrowse", "-noverify", "-noautoopen", "-readwrite", "-mountpoint", $mountPoint, $writableDmgFile)
		$dmgAttached = $true
		# 写入背景与预设图标布局，无需启动 Finder 或申请自动化权限。
		Invoke-NativeCommand -Name $finderLayoutTool -Arguments @($bundleLayout, (Join-Path $mountPoint $backgroundName), (Join-Path $mountPoint ".DS_Store"))
		$volumeIcon = Join-Path $mountPoint ".VolumeIcon.icns"
		Invoke-NativeCommand -Name "SetFile" -Arguments @("-a", "C", $mountPoint)
		Invoke-NativeCommand -Name "SetFile" -Arguments @("-a", "V", $volumeIcon)
	}
	finally {
		if ($dmgAttached) {
			Invoke-NativeCommand -Name "hdiutil" -Arguments @("detach", $mountPoint)
			$dmgAttached = $false
		}
	}
	Invoke-NativeCommand -Name "hdiutil" -Arguments @("convert", $writableDmgFile, "-format", "UDZO", "-o", $pendingDmgFile)
	$diskImageIdentifier = "$BundleIdentifier.dmg"
	Write-Host "使用 Developer ID 身份签名 DMG：$SigningIdentity"
	Invoke-NativeCommand -Name "codesign" -Arguments @("--force", "--timestamp", "--sign", $SigningIdentity, "--identifier", $diskImageIdentifier, $pendingDmgFile)
	Invoke-NativeCommand -Name "codesign" -Arguments @("--verify", "--strict", $pendingDmgFile)
	Write-Host '[阶段] 等待 DMG 公证'
	. (Join-Path (Split-Path -Parent $PSScriptRoot) 'publish-openclaw.ps1')
	$checkpointPath = New-MacDmgNotaryCheckpoint -DmgPath $pendingDmgFile -RootDirectory $RootDirectory -Profile $NotaryKeychainProfile -Identity $SigningIdentity -Bundle $BundleIdentifier -StagingHash (Get-OpenClawTreeHash $PublishDirectory) -ArtifactEnvironment $ArtifactEnvironment
	Complete-MacDmgNotarization -CheckpointPath $checkpointPath -OutputDirectory $OutputDirectory
}
finally {
	if ($dmgAttached) {
		Invoke-NativeCommand -Name "hdiutil" -Arguments @("detach", $mountPoint)
	}
	if (Test-Path -LiteralPath $stagingDirectory) {
		Remove-Item -LiteralPath $stagingDirectory -Recurse -Force
	}
}

if (-not (Test-Path -LiteralPath $dmgFile -PathType Leaf)) {
	throw "未生成 macOS 安装包：$dmgFile"
}

Write-Host "macOS 安装包生成完成：$dmgFile"
