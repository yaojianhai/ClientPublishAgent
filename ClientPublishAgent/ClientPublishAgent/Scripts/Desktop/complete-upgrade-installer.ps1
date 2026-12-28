# 只接收已上传的升级归档。补做安装包时使用归档内容，不依赖后来可能变化的暂存目录。
param(
	[Parameter(Mandatory)][string]$RootDirectory,
	[Parameter(Mandatory)][string]$RuntimeIdentifier,
	[Parameter(Mandatory)][string]$Archive,
	[Parameter(Mandatory)]$State,
	[switch]$Retry
)
$ErrorActionPreference = 'Stop'
$next = $State.Next
$current = $State.Current
$settings = $State.Installer
$beta = [bool]$State.Beta
. (Join-Path $PSScriptRoot 'publish-root-config.ps1')
Assert-DesktopPublishRoot $RootDirectory $RuntimeIdentifier -Beta:$beta -Archive

if ($RuntimeIdentifier -like 'osx-*') {
	Write-Host '[阶段] 输出 macOS 安装包'
	$output = $settings.OutputDirectory
	[void][IO.Directory]::CreateDirectory($output)
	$prefix = if ($beta) { 'WarrenqF1-beta' } else { 'WarrenqF1' }
	$target = Join-Path $output "$prefix-$next-$RuntimeIdentifier.dmg"
	$temp = Join-Path $output ('.installer-' + [guid]::NewGuid().ToString('N') + '.tmp')
	$zip = [IO.Compression.ZipFile]::OpenRead($Archive)
	try {
		$image = $zip.GetEntry("app_v${current}_to_v$next.dmg")
		if (!$image -or !$image.Length) { throw '已上传的归档缺少完整 DMG。' }
		[IO.Compression.ZipFileExtensions]::ExtractToFile($image,$temp)
		if ([IO.File]::Exists($target)) {
			if ((Get-FileHash -LiteralPath $target).Hash -ne (Get-FileHash -LiteralPath $temp).Hash) {
				throw "已有同名安装包且内容不同，未覆盖：$target"
			}
		} else { [IO.File]::Move($temp, $target) }
		Write-Host "[结果] 已输出公证通过的安装包：$target"
	} finally {
		$zip.Dispose()
		[IO.File]::Delete($temp)
	}
	return
}

$source = Join-Path $RootDirectory 'OldRelease'
$work = $null
try {
	if ($Retry) {
		# 上传流程已核对外层 ZIP 的 SHA-256。以其中的完整包为准，避免补做时使用不同的编译结果。
		$work = Join-Path $RootDirectory ('.installer-' + [guid]::NewGuid().ToString('N'))
		[void][IO.Directory]::CreateDirectory($work)
		$full = Join-Path $work 'full.zip'
		$source = Join-Path $work 'release'
		$zip = [IO.Compression.ZipFile]::OpenRead($Archive)
		try {
			$entry = $zip.GetEntry("full_v$next.zip")
			if (!$entry -or !$entry.Length) { throw '已上传的归档缺少完整升级包。' }
			[IO.Compression.ZipFileExtensions]::ExtractToFile($entry,$full)
		} finally { $zip.Dispose() }
		[IO.Compression.ZipFile]::ExtractToDirectory($full,$source)
	}
	$manifest = Get-Content -LiteralPath (Join-Path $source 'generalupdate.manifest.json') -Raw | ConvertFrom-Json
	if ($manifest.clientVersion -cne $next) { throw '安装包输入版本与已上传升级包不一致。' }
	if ($RuntimeIdentifier -like 'win-*') {
		. (Join-Path $PSScriptRoot 'win-package/release-windows.ps1')
		Complete-WindowsRelease -Root $RootDirectory -Current $current -Next $next -Kind installer -Backup $false -InstallerSource $source -Beta:$beta
	} elseif ($RuntimeIdentifier -like 'linux-*') {
		& (Join-Path $PSScriptRoot 'linux-package/linux-upgrade&package.ps1') -RuntimeIdentifier $RuntimeIdentifier `
			-CurrentVersion $current -NextVersion $next -RootDirectory $RootDirectory -InstallerSource $source `
			-SourceDirectory $settings.SourceDirectory -OutputDirectory $settings.OutputDirectory -BundleIdentifier $settings.BundleIdentifier -Beta:$beta
	} else { throw "不支持的安装包平台：$RuntimeIdentifier" }
} finally {
	if ($work -and [IO.Directory]::Exists($work)) { [IO.Directory]::Delete($work,$true) }
}
