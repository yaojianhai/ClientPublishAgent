function Move-MacOfficeResources {
	param(
		[Parameter(Mandatory)][string]$MacOsDirectory,
		[Parameter(Mandatory)][string]$ResourcesDirectory
	)

	foreach ($addin in @(Get-ChildItem -LiteralPath $MacOsDirectory -Force | Where-Object { $_.Name -cin @('Addin', 'AddIn') })) {
		$name = $addin.Name
		$addinDirectory = $addin.FullName
		$officeDirectory = Join-Path $addinDirectory 'Office'
		if (-not (Test-Path -LiteralPath $officeDirectory)) { continue }
		$office = Get-Item -LiteralPath $officeDirectory -Force
		if (-not $office.PSIsContainer -or ($office.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
			throw "Office 资源路径不是普通目录：$officeDirectory"
		}
		$resourceAddinDirectory = Join-Path $ResourcesDirectory $name
		New-Item -ItemType Directory -Path $resourceAddinDirectory -Force | Out-Null
		Move-Item -LiteralPath $officeDirectory -Destination (Join-Path $resourceAddinDirectory 'Office')
		& ln -s "../../Resources/$name/Office" $officeDirectory
		if ($LASTEXITCODE -ne 0) { throw "无法创建 Office 资源链接：$officeDirectory" }
		if (-not (Test-Path -LiteralPath $officeDirectory -PathType Container)) { throw "Office 资源链接无效：$officeDirectory" }
	}
}

function Move-MacAiResources {
	param(
		[Parameter(Mandatory)][string]$MacOsDirectory,
		[Parameter(Mandatory)][string]$ResourcesDirectory
	)
	$source = Join-Path $MacOsDirectory 'WarrenqAIEngine/warrenqai'
	if (-not (Test-Path -LiteralPath $source)) { return }
	$item = Get-Item -LiteralPath $source -Force
	if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
		throw "AI 资源路径不是普通目录：$source"
	}
	$destination = Join-Path $ResourcesDirectory 'WarrenqAIEngine'
	New-Item -ItemType Directory -Path $destination -Force | Out-Null
	Move-Item -LiteralPath $source -Destination (Join-Path $destination 'warrenqai')
	& ln -s '../../Resources/WarrenqAIEngine/warrenqai' $source
	if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $source -PathType Container)) {
		throw "无法创建 AI 资源链接：$source"
	}
}

function Test-MacMachOFile {
	param([Parameter(Mandatory)][string]$Path)

	$header = [byte[]]::new(4)
	$stream = [IO.File]::OpenRead($Path)
	try {
		if ($stream.Read($header, 0, $header.Length) -ne $header.Length) { return $false }
	}
	finally {
		$stream.Dispose()
	}

	$magic = [Convert]::ToHexString($header)
	if ($magic -in @('FEEDFACE', 'CEFAEDFE', 'FEEDFACF', 'CFFAEDFE')) { return $true }
	if ($magic -notin @('CAFEBABE', 'BEBAFECA', 'CAFEBABF', 'BFBAFECA')) { return $false }

	# Java class 文件和部分 Mach-O 通用二进制具有相同的起始字节。
	$description = & file -b -- $Path
	if ($LASTEXITCODE -ne 0) { throw "无法识别发布文件类型：$Path" }
	return (($description -join ' ') -match '^Mach-O')
}

function Get-MacPublishedResourceLayout {
	param([Parameter(Mandatory)][string]$Directory)

	$containsCodeOrLinks = $false
	$moves = [Collections.Generic.List[IO.FileSystemInfo]]::new()
	foreach ($item in Get-ChildItem -LiteralPath $Directory -Force) {
		if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
			# 保留已有链接及所在目录，避免改变其他相对链接的目标。
			$containsCodeOrLinks = $true
		}
		elseif ($item.PSIsContainer) {
			if ($item.Extension -in @('.app', '.framework', '.appex', '.xpc', '.bundle', '.plugin')) {
				$containsCodeOrLinks = $true
				continue
			}

			$child = Get-MacPublishedResourceLayout -Directory $item.FullName
			if ($child.ContainsCodeOrLinks) {
				$containsCodeOrLinks = $true
				$moves.AddRange($child.Moves)
			}
			else { $moves.Add($item) }
		}
		elseif (Test-MacMachOFile -Path $item.FullName) {
			$containsCodeOrLinks = $true
		}
		else { $moves.Add($item) }
	}
	return [pscustomobject]@{ ContainsCodeOrLinks = $containsCodeOrLinks; Moves = $moves }
}

function Move-MacPublishedResources {
	param(
		[Parameter(Mandatory)][string]$MacOsDirectory,
		[Parameter(Mandatory)][string]$ResourcesDirectory
	)

	$layout = Get-MacPublishedResourceLayout -Directory $MacOsDirectory
	$payloadDirectory = Join-Path $ResourcesDirectory 'PublishedFiles'
	foreach ($item in $layout.Moves) {
		$relativePath = [IO.Path]::GetRelativePath($MacOsDirectory, $item.FullName)
		$destination = Join-Path $payloadDirectory $relativePath
		$originalParent = [IO.Path]::GetDirectoryName($item.FullName)
		$linkTarget = [IO.Path]::GetRelativePath($originalParent, $destination)
		if (Test-Path -LiteralPath $destination) { throw "macOS 资源目标路径重复：$destination" }
		New-Item -ItemType Directory -Path ([IO.Path]::GetDirectoryName($destination)) -Force | Out-Null
		Move-Item -LiteralPath $item.FullName -Destination $destination
		& ln -s $linkTarget $item.FullName
		if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $item.FullName)) {
			throw "无法创建 macOS 资源链接：$relativePath"
		}
	}
}
