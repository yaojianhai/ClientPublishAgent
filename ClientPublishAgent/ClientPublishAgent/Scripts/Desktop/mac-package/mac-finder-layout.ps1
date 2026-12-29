function Read-FinderUInt32BE($reader) {
	return [Net.IPAddress]::NetworkToHostOrder($reader.ReadInt32())
}

# Finder 按物理尺寸显示背景。两档背景均须对应 540 × 300 点窗口。
function Assert-FinderBackground([string]$path, [ValidateSet(1,2)][int]$scale) {
	$reader = [IO.BinaryReader]::new([IO.File]::OpenRead($path))
	try {
		if ([Convert]::ToHexString($reader.ReadBytes(16)) -cne '89504E470D0A1A0A0000000D49484452') {
			throw "DMG 背景不是有效的 PNG：$path"
		}
		if ((Read-FinderUInt32BE $reader) -ne (540 * $scale) -or (Read-FinderUInt32BE $reader) -ne (300 * $scale)) {
			throw "DMG 背景尺寸应为 $(540 * $scale) × $(300 * $scale) 像素：$path"
		}
		$reader.BaseStream.Position = 33
		while ($reader.BaseStream.Position -lt $reader.BaseStream.Length) {
			$length = Read-FinderUInt32BE $reader
			$name = [Text.Encoding]::ASCII.GetString($reader.ReadBytes(4))
			if ($name -ceq 'pHYs') {
				# PNG 使用整数像素/米表示分辨率，允许 DPI 换算时的取整差异。
				$x = Read-FinderUInt32BE $reader
				$y = Read-FinderUInt32BE $reader
				if ($length -ne 9 -or $x -ne $y -or [Math]::Abs($x * 0.0254 - 72 * $scale) -gt 0.03 -or $reader.ReadByte() -ne 1) {
					throw "DMG 背景分辨率应为 $(72 * $scale) DPI：$path"
				}
				return
			}
			if ($name -ceq 'IDAT' -or $length -lt 0) { break }
			$reader.BaseStream.Position += $length + 4
		}
		throw 'DMG 背景缺少分辨率信息'
	} finally { $reader.Dispose() }
}

# Finder 以完整文件名匹配 Iloc。复用正式版的坐标，只替换模板末尾的应用文件名。
function New-MacFinderLayout {
	param(
		[Parameter(Mandatory)][string]$Template,
		[Parameter(Mandatory)][string]$BundleName,
		[Parameter(Mandatory)][string]$Destination
	)
	$layout = [IO.File]::ReadAllBytes($Template)
	# 与 set-finder-background.c 使用同一个 4 KiB 叶节点。
	$leaf = 8196
	$end = $leaf + 4096
	if ($layout.Length -ne 16388 -or [Text.Encoding]::ASCII.GetString($layout, 4, 4) -cne 'Bud1' -or
		[BitConverter]::ToInt64($layout, $leaf) -ne [Net.IPAddress]::HostToNetworkOrder([long]6)) {
		throw 'Finder 布局模板的叶节点与预期不符。'
	}

	# 记录由大端 UTF-16 字符数、文件名、Iloc/blob、长度和 16 字节位置数据组成。
	$utf16 = [Text.Encoding]::BigEndianUnicode
	$original = 'Warrenq F1.app'
	$prefix = [BitConverter]::GetBytes([Net.IPAddress]::HostToNetworkOrder($original.Length))
	[byte[]]$marker = $prefix + $utf16.GetBytes($original) + [Text.Encoding]::ASCII.GetBytes('Ilocblob') +
		[BitConverter]::GetBytes([Net.IPAddress]::HostToNetworkOrder([int]16))
	# Latin1 一一映射字节，使索引与二进制偏移一致。
	$node = [Text.Encoding]::Latin1.GetString($layout, $leaf, $end - $leaf)
	$key = [Text.Encoding]::Latin1.GetString($marker)
	$offset = $node.IndexOf($key, [StringComparison]::Ordinal)
	if ($offset -lt 8 -or $offset -ne $node.LastIndexOf($key, [StringComparison]::Ordinal)) {
		throw 'Finder 布局中缺少唯一的应用图标位置。'
	}
	# 两侧 100 点图标须与背景箭头共用 y=150 的中心线，防止混用旧布局。
	$applicationsKey = [Text.Encoding]::Latin1.GetString($utf16.GetBytes('Applications')) + 'Ilocblob'
	$applicationsOffset = $node.IndexOf($applicationsKey, [StringComparison]::Ordinal)
	if ($applicationsOffset -lt 8) { throw 'Finder 布局缺少 Applications 图标。' }
	$left = $leaf + $offset + $marker.Length
	$right = $leaf + $applicationsOffset + $applicationsKey.Length + 4
	if ([Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($layout, $left)) -ne 145 -or
		[Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($layout, $right)) -ne 395 -or
		[Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($layout, $left + 4)) -ne 150 -or
		[Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($layout, $right + 4)) -ne 150) {
		throw '图标位置与高清背景不匹配，请同步更新 finder-layout.dsstore 和背景图。'
	}
	$record = $leaf + $offset
	$oldData = $record + 4 + 2 * $original.Length
	$newData = $record + 4 + 2 * $BundleName.Length
	$dataSize = 8 + 4 + 16
	if ($newData + $dataSize -gt $end -or $oldData + $dataSize -gt $end -or
		$node.Substring($oldData + $dataSize - $leaf).Trim([char]0).Length) {
		throw 'Finder 应用图标记录不在叶节点末尾或空间不足。'
	}
	[Array]::Copy($layout, $oldData, $layout, $newData, $dataSize)
	[BitConverter]::GetBytes([Net.IPAddress]::HostToNetworkOrder($BundleName.Length)).CopyTo($layout, $record)
	$utf16.GetBytes($BundleName).CopyTo($layout, $record + 4)
	[Array]::Clear($layout, $newData + $dataSize, $end - $newData - $dataSize)
	[IO.File]::WriteAllBytes($Destination, $layout)
}

function Initialize-MacFinderBackground {
	param([string]$BackgroundPath, [string]$LayoutTool)
	$normal = Join-Path $PSScriptRoot 'finder-background.png'
	$retina = Join-Path $PSScriptRoot 'finder-background@2x.png'
	$source = Join-Path $PSScriptRoot 'set-finder-background.c'
	foreach ($asset in $normal, $retina, $source) {
		if (!(Test-Path -LiteralPath $asset -PathType Leaf)) { throw "未找到 DMG 安装窗口资源：$asset" }
	}
	Assert-FinderBackground $normal 1
	Assert-FinderBackground $retina 2
	# 两档背景共用同一逻辑尺寸，Finder 可按显示器像素密度选择。
	New-Item -ItemType Directory -Path (Split-Path -Parent $BackgroundPath) -Force | Out-Null
	Invoke-NativeCommand 'tiffutil' @('-cathidpicheck', $normal, $retina, '-out', $BackgroundPath)
	if (!(Test-Path -LiteralPath $BackgroundPath -PathType Leaf) -or (Get-Item -LiteralPath $BackgroundPath -Force).Length -eq 0) {
		throw "未生成 DMG 高清背景：$BackgroundPath"
	}
	Invoke-NativeCommand 'xcrun' @('clang', '-Wno-deprecated-declarations', $source,
		'-framework', 'CoreServices', '-framework', 'CoreFoundation', '-o', $LayoutTool)
}

function Mount-MacFinderDmg {
	param(
		[Parameter(Mandatory)][string]$Image,
		[Parameter(Mandatory)][ValidateSet('-readwrite','-readonly')][string]$Mode
	)
	# 两次都使用系统选择的卷挂载点。并行打包同名卷时，必须分别读取本次 attach 的结果。
	$attached = Invoke-NativeCommand 'hdiutil' @('attach', '-plist', '-nobrowse', '-noverify', '-noautoopen', $Mode, $Image)
	$info = [xml]($attached -join "`n")
	$entities = '/plist/dict/key[.="system-entities"]/following-sibling::array[1]/dict'
	$mounts = $info.SelectNodes("$entities/key[.='mount-point']/following-sibling::string[1]")
	if ($mounts.Count -ne 1 -or [string]::IsNullOrWhiteSpace($mounts[0].InnerText)) {
		$device = $info.SelectSingleNode("$entities/key[.='dev-entry']/following-sibling::string[1]")
		if ($device) { Invoke-NativeCommand 'hdiutil' @('detach', $device.InnerText) | Out-Host }
		throw "无法确定安装镜像的唯一挂载目录：$Image"
	}
	return $mounts[0].InnerText
}

function New-MacFinderDmg {
	param(
		[Parameter(Mandatory)][string]$Contents,
		[Parameter(Mandatory)][string]$VolumeName,
		[Parameter(Mandatory)][string]$Layout,
		[Parameter(Mandatory)][string]$LayoutTool,
		[Parameter(Mandatory)][string]$BackgroundName,
		[Parameter(Mandatory)][string]$Destination
	)
	$work = Split-Path -Parent ([IO.Path]::GetFullPath($Destination))
	$writable = Join-Path $work 'WarrenqF1.rw.dmg'
	Invoke-NativeCommand 'hdiutil' @('create', '-volname', $VolumeName, '-srcfolder', $Contents, '-ov', '-format', 'UDRW', $writable)

	$mount = Mount-MacFinderDmg -Image $writable -Mode '-readwrite'
	try {
		# 别名保存在卷内的 .DS_Store，生成前先创建该文件作为相对定位的起点。
		$store = Join-Path $mount '.DS_Store'
		Copy-Item -LiteralPath $Layout -Destination $store -Force
		Invoke-NativeCommand $LayoutTool @('--write', $mount, (Join-Path $mount $BackgroundName))
		Invoke-NativeCommand 'SetFile' @('-a', 'C', $mount)
		Invoke-NativeCommand 'SetFile' @('-a', 'V', (Join-Path $mount '.VolumeIcon.icns'))
	}
	finally {
		Invoke-NativeCommand 'hdiutil' @('detach', $mount)
	}

	Invoke-NativeCommand 'hdiutil' @('convert', $writable, '-format', 'UDZO', '-o', $Destination)
	# 按用户打开成品时的方式挂载，仍从只读成品回读并校验，失败时禁止签名和公证。
	$checkMount = Mount-MacFinderDmg -Image $Destination -Mode '-readonly'
	try {
		Write-Host "校验 DMG 安装背景（写入卷：$mount，成品卷：$checkMount）"
		Invoke-NativeCommand $LayoutTool @('--verify', $checkMount, (Join-Path $checkMount $BackgroundName))
	}
	finally {
		Invoke-NativeCommand 'hdiutil' @('detach', $checkMount)
	}
}
