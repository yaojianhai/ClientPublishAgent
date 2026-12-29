$ErrorActionPreference = 'Stop'
$mac = Join-Path (Split-Path -Parent $PSScriptRoot) 'ClientPublishAgent/Scripts/Desktop/mac-package'
. (Join-Path $mac 'mac-finder-layout.ps1')
$template = Join-Path $mac 'finder-layout.dsstore'

# 按记录逐项读取，确保文件名变长后仍能解析整个叶节点。
function Read-IconPositions($path) {
	$reader = [IO.BinaryReader]::new([IO.File]::OpenRead($path))
	try {
		$reader.BaseStream.Position = 8196
		if ((Read-FinderUInt32BE $reader) -ne 0) { throw '布局不是叶节点' }
		$count = Read-FinderUInt32BE $reader
		$icons = @{}
		for ($i = 0; $i -lt $count; $i++) {
			$name = [Text.Encoding]::BigEndianUnicode.GetString($reader.ReadBytes(2 * (Read-FinderUInt32BE $reader)))
			$key = [Text.Encoding]::ASCII.GetString($reader.ReadBytes(8))
			if ($key -ceq 'Ilocblob') {
				if ((Read-FinderUInt32BE $reader) -ne 16) { throw '图标坐标长度错误' }
				$icons.Add($name, @((Read-FinderUInt32BE $reader), (Read-FinderUInt32BE $reader)))
				$reader.BaseStream.Position += 8
			} elseif ($key.EndsWith('blob')) {
				$size = Read-FinderUInt32BE $reader
				$reader.BaseStream.Position += $size
			} elseif ($key -in 'icvltype', 'vSrnlong') {
				$reader.BaseStream.Position += 4
			} else { throw "未知布局记录 $key" }
		}
		return $icons
	} finally { $reader.Dispose() }
}

# 先模拟同名卷的后缀变化，再模拟校验失败。两次挂载均须使用本次 plist 中的真实路径。
function Test-FinderDmgMounts($options, [switch]$FailVerification) {
	$writableMount = Join-Path $root '安装 Warrenq F1 beta & QA 1'
	$readonlyMount = Join-Path $root '安装 Warrenq F1 beta & QA 2'
	New-Item -ItemType Directory -Path $writableMount, $readonlyMount -Force | Out-Null
	$events = [Collections.Generic.List[string]]::new()
	function Invoke-NativeCommand([string]$Name, [string[]]$Arguments) {
		if ($Name -eq 'hdiutil') {
			$events.Add($Arguments[0])
			if ($Arguments[0] -eq 'attach') {
				if ($Arguments -contains '-mountpoint' -or $Arguments -notcontains '-plist') { throw '读写均应使用系统卷挂载路径' }
				if ($Arguments[-1] -ceq $options.Destination) {
					if ($Arguments -notcontains '-readonly') { throw '成品必须只读挂载' }
					$escaped = [Security.SecurityElement]::Escape($readonlyMount)
				} else {
					if ($Arguments -notcontains '-readwrite' -or $Arguments[-1] -notlike '*.rw.dmg') { throw '写入镜像错误' }
					$escaped = [Security.SecurityElement]::Escape($writableMount)
				}
				return @"
<plist><dict><key>system-entities</key><array>
<dict><key>dev-entry</key><string>/dev/disk7</string></dict>
<dict><key>mount-point</key><string>$escaped</string></dict>
</array></dict></plist>
"@
			}
			if ($Arguments[0] -eq 'detach') { $events.Add($Arguments[1]) }
		} elseif ($Name -eq $options.LayoutTool) {
			$verify = $Arguments[0] -ceq '--verify'
			$expected = if ($verify) { $readonlyMount } else { $writableMount }
			if ($Arguments[1] -cne $expected -or $Arguments[2] -cne (Join-Path $expected $options.BackgroundName)) {
				throw '未使用当前卷内的背景图'
			}
			if ($verify) {
				$events.Add('verify')
				if ($FailVerification) { throw '模拟背景别名失效' }
				return
			}
			$store = Join-Path $writableMount '.DS_Store'
			if ($Arguments[0] -cne '--write' -or (Get-FileHash -LiteralPath $store).Hash -ne (Get-FileHash -LiteralPath $options.Layout).Hash) {
				throw '写入背景前应在目标卷上准备好 .DS_Store'
			}
			$events.Add('write')
		}
	}
	try {
		New-MacFinderDmg @options
		if ($FailVerification) { throw '背景验证失败后仍然继续打包' }
	}
	catch { if (!$FailVerification -or $_.Exception.Message -cne '模拟背景别名失效') { throw } }
	if (($events -join '|') -cne "create|attach|write|detach|$writableMount|convert|attach|verify|detach|$readonlyMount") {
		throw "镜像挂载或验证顺序错误：$events"
	}
}

$root = [IO.Directory]::CreateTempSubdirectory('finder-').FullName
$output = Join-Path $root 'bundle-layout.dsstore'
try {
	Assert-FinderBackground (Join-Path $mac 'finder-background.png') 1
	Assert-FinderBackground (Join-Path $mac 'finder-background@2x.png') 2
	foreach ($app in 'Warrenq F1.app', 'Warrenq F1 beta.app') {
		New-MacFinderLayout -Template $template -BundleName $app -Destination $output
		$icons = Read-IconPositions $output
		if ($icons.Count -ne 2 -or ($icons[$app] -join ',') -ne '145,150' -or
			($icons['Applications'] -join ',') -ne '395,150') { throw "$app 与 Applications 的位置不符合预期" }
		if ($app -ceq 'Warrenq F1.app' -and (Get-FileHash $output).Hash -ne (Get-FileHash $template).Hash) {
			throw '正式版布局发生变化'
		}
		Write-Host "$app (145,150)  Applications (395,150)"
	}
	$options = @{
		Contents = Join-Path $root 'contents'
		VolumeName = '安装 Warrenq F1 beta'
		Layout = $output
		LayoutTool = Join-Path $root 'set-finder-background'
		BackgroundName = '.background/install.tiff'
		Destination = Join-Path $root 'beta.dmg'
	}
	Test-FinderDmgMounts $options
	Test-FinderDmgMounts $options -FailVerification
	Write-Host '背景引用失效时已停止打包并卸载镜像（模拟）。'

	if ($IsMacOS) {
		# 使用真实的 macOS 文件别名和双分辨率 TIFF，无需应用签名或公证。
		function Invoke-NativeCommand([string]$Name, [string[]]$Arguments) {
			& $Name @Arguments
			if ($LASTEXITCODE -ne 0) { throw "$Name 执行失败（$LASTEXITCODE）" }
		}
		Initialize-MacFinderBackground -BackgroundPath (Join-Path $options.Contents $options.BackgroundName) -LayoutTool $options.LayoutTool
		New-Item -ItemType Directory -Path (Join-Path $options.Contents 'Warrenq F1 beta.app') -Force | Out-Null
		Copy-Item -LiteralPath (Join-Path $mac 'warrenq.icns') -Destination (Join-Path $options.Contents '.VolumeIcon.icns')
		Invoke-NativeCommand 'ln' @('-s', '/Applications', (Join-Path $options.Contents 'Applications'))
		New-MacFinderDmg @options
		Write-Host '测试版 DMG 重新挂载后背景引用验证通过。'
		# 同一卷里存在其他文件时，解析器不能仅凭文件存在就判为正确。
		$mount = Mount-MacFinderDmg -Image $options.Destination -Mode '-readonly'
		try {
			$tool = $options.LayoutTool
			$diagnostic = & $tool '--verify' $mount (Join-Path $mount '.VolumeIcon.icns') 2>&1
			if ($LASTEXITCODE -eq 0 -or ($diagnostic -join ' ') -notmatch 'FSCompareFSRefs=') {
				throw "预期拒绝错误的背景目标，实际输出：$diagnostic"
			}
			Write-Host '已确认可识别背景别名指向错误文件。'
		}
		finally { Invoke-NativeCommand 'hdiutil' @('detach', $mount) }
	}
} finally {
	Remove-Item -LiteralPath $root -Recurse -Force
}
