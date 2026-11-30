$ErrorActionPreference = 'Stop'
if ($IsWindows) {
	function ln {
		$linkTarget = $args[1].Replace('/', '\')
		$link = $args[2]
		$targetPath = [IO.Path]::GetFullPath($linkTarget, [IO.Path]::GetDirectoryName($link))
		if ([IO.Directory]::Exists($targetPath)) { [IO.Directory]::CreateSymbolicLink($link, $linkTarget) | Out-Null }
		else { [IO.File]::CreateSymbolicLink($link, $linkTarget) | Out-Null }
		$global:LASTEXITCODE = 0
	}
}
$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'ClientPublishAgent/Scripts/Desktop/mac-package'
$root = Join-Path ([IO.Path]::GetTempPath()) ('mac-office-check-' + [guid]::NewGuid().ToString('N'))
$app = Join-Path $root 'Test.app'
$macos = Join-Path $app 'Contents/MacOS'
$resources = Join-Path $app 'Contents/Resources'
$office = Join-Path $macos 'Addin/Office'
try {
	New-Item -ItemType Directory -Path (Join-Path $office 'packages/onlyoffice/9.4.0-develop'), $resources -Force | Out-Null
	Set-Content -LiteralPath (Join-Path $office 'index.html') -Value 'office-home'
	Set-Content -LiteralPath (Join-Path $office 'packages/onlyoffice/9.4.0-develop/example.js') -Value 'office-sdk'
	Set-Content -LiteralPath (Join-Path $macos 'unrelated.txt') -Value 'unchanged'
	$ai = Join-Path $macos 'WarrenqAIEngine/warrenqai'
	New-Item -ItemType Directory -Path $ai -Force | Out-Null
	Set-Content -LiteralPath (Join-Path $ai 'LICENSE') -Value 'license text'
	Set-Content -LiteralPath (Join-Path $ai 'dist.7z') -Value 'archive'

	$update = Join-Path $macos 'update'
	$grammars = Join-Path $macos 'grammars.v1'
	New-Item -ItemType Directory -Path $update, $grammars -Force | Out-Null
	Set-Content -LiteralPath (Join-Path $macos 'update-settings.json') -Value '{"Enabled":true}'
	Set-Content -LiteralPath (Join-Path $macos 'generalupdate.manifest.json') -Value '{"clientVersion":"1.2.3"}'
	Set-Content -LiteralPath (Join-Path $update 'Updater.deps.json') -Value '{}'
	Set-Content -LiteralPath (Join-Path $update 'Updater.dll') -Value 'managed assembly fixture'
	Set-Content -LiteralPath (Join-Path $grammars 'readme.txt') -Value 'syntax data'
	$executable = Join-Path $macos 'Test'
	$helper = Join-Path $update 'Helper'
	if ($IsMacOS) {
		$arch = (& uname -m).Trim()
		$toolArch = switch ($arch) { 'arm64' { 'arm64' } 'x86_64' { 'x64' } default { throw "不支持的架构：$arch" } }
		$testBinary = Join-Path $scripts "$toolArch/GeneralUpdate.Tools.Cmd"
		Copy-Item -LiteralPath $testBinary -Destination $executable
		Copy-Item -LiteralPath $testBinary -Destination $helper
	}
	else {
		$machHeader = [Convert]::FromHexString('CFFAEDFE')
		[IO.File]::WriteAllBytes($executable, $machHeader)
		[IO.File]::WriteAllBytes($helper, $machHeader)
	}

	. (Join-Path $scripts 'mac-office-resources.ps1')
	Move-MacOfficeResources -MacOsDirectory $macos -ResourcesDirectory $resources
	Move-MacAiResources -MacOsDirectory $macos -ResourcesDirectory $resources
	Move-MacPublishedResources -MacOsDirectory $macos -ResourcesDirectory $resources

	foreach ($relativePath in @('update-settings.json', 'generalupdate.manifest.json', 'update/Updater.deps.json', 'update/Updater.dll', 'grammars.v1')) {
		$resource = Get-Item -LiteralPath (Join-Path $macos $relativePath)
		if ([string]::IsNullOrEmpty($resource.LinkTarget) -or [IO.Path]::IsPathRooted($resource.LinkTarget) -or
			-not (Test-Path -LiteralPath (Join-Path $resources "PublishedFiles/$relativePath"))) {
			throw "发布资源没有移到 Resources 并保留相对路径：$relativePath"
		}
	}
	if (-not (Get-Content -LiteralPath (Join-Path $macos 'update-settings.json') -Raw | ConvertFrom-Json).Enabled -or
		(Get-Content -LiteralPath (Join-Path $macos 'generalupdate.manifest.json') -Raw | ConvertFrom-Json).clientVersion -ne '1.2.3') {
		throw '更新器无法通过原路径读取配置和版本清单。'
	}
	foreach ($binary in $executable, $helper) {
		if (-not (Test-Path -LiteralPath $binary -PathType Leaf) -or (Get-Item -LiteralPath $binary).LinkTarget) {
			throw "Mach-O 文件没有留在原路径：$binary"
		}
	}

	$aiLink = Get-Item -LiteralPath $ai -Force
	if (-not ($aiLink.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $aiLink.LinkTarget.Replace('\', '/') -cne '../../Resources/WarrenqAIEngine/warrenqai') { throw 'AI 资源链接不正确。' }
	if ((Get-Content -LiteralPath (Join-Path $ai 'LICENSE') -Raw).Trim() -cne 'license text' -or
		-not (Test-Path -LiteralPath (Join-Path $resources 'WarrenqAIEngine/warrenqai/dist.7z'))) { throw 'AI 资源运行时路径不可用。' }
	$link = Get-Item -LiteralPath $office -Force
	if (-not ($link.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw '原 Office 路径不是符号链接。' }
	if ($link.LinkTarget.Replace('\', '/') -cne '../../Resources/Addin/Office') { throw "Office 链接目标不正确：$($link.LinkTarget)" }
	if ((Get-Content -LiteralPath (Join-Path $office 'index.html') -Raw).Trim() -cne 'office-home' -or
		(Get-Content -LiteralPath (Join-Path $office 'packages/onlyoffice/9.4.0-develop/example.js') -Raw).Trim() -cne 'office-sdk') {
		throw '原运行时路径不能读取 Office 资源。'
	}
	if (-not (Test-Path -LiteralPath (Join-Path $resources 'Addin/Office/packages/onlyoffice/9.4.0-develop/example.js')) -or
		-not (Test-Path -LiteralPath (Join-Path $macos 'unrelated.txt'))) { throw '资源迁移或其他文件保留失败。' }
	if ($IsMacOS) {
		& chmod +x $executable $helper
		if ($LASTEXITCODE -ne 0) { throw '无法设置测试程序权限。' }
		& codesign --force --sign - $helper
		if ($LASTEXITCODE -ne 0) { throw '嵌套测试程序签名失败。' }
		$plist = '<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleExecutable</key><string>Test</string><key>CFBundleIdentifier</key><string>com.example.officecheck</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>'
		[IO.File]::WriteAllText((Join-Path $app 'Contents/Info.plist'), $plist)
		& codesign --force --sign - $app
		if ($LASTEXITCODE -ne 0) { throw '包含发布资源的应用签名失败。' }
		& ditto $app (Join-Path $root 'Copy.app')
		if ($LASTEXITCODE -ne 0) { throw '复制签名应用失败。' }
		& codesign --verify --deep --strict (Join-Path $root 'Copy.app')
		if ($LASTEXITCODE -ne 0) { throw '复制后的应用签名验证失败。' }
		if ((Get-Content -LiteralPath (Join-Path $root 'Copy.app/Contents/MacOS/Addin/Office/index.html') -Raw).Trim() -cne 'office-home') { throw '复制后 Office 路径不可用。' }
		if ((Get-Content -LiteralPath (Join-Path $root 'Copy.app/Contents/MacOS/WarrenqAIEngine/warrenqai/LICENSE') -Raw).Trim() -cne 'license text') { throw '复制后 AI 资源路径不可用。' }
		if (-not (Get-Content -LiteralPath (Join-Path $root 'Copy.app/Contents/MacOS/update-settings.json') -Raw | ConvertFrom-Json).Enabled) { throw '复制后更新配置不可用。' }
	}
	Write-Host 'macOS 应用资源布局检查通过。'
} finally {
	if ((Test-Path -LiteralPath $root) -and (Resolve-Path -LiteralPath $root).Path -eq $root) {
		Remove-Item -LiteralPath $root -Recurse -Force
	}
}
