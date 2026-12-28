$ErrorActionPreference = 'Stop'
$mac = Join-Path (Split-Path -Parent $PSScriptRoot) 'ClientPublishAgent/Scripts/Desktop/mac-package'
. (Join-Path $mac 'mac-finder-layout.ps1')
$template = Join-Path $mac 'finder-layout.dsstore'
$output = Join-Path ([IO.Path]::GetTempPath()) ("finder-" + [guid]::NewGuid().ToString('N') + ".dsstore")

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
} finally {
	if (Test-Path -LiteralPath $output) { Remove-Item -LiteralPath $output }
}
