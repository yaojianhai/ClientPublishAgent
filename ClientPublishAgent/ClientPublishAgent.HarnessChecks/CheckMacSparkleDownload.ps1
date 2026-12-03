$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'ClientPublishAgent/Scripts/Desktop/publish-root-config.ps1')

$root = [IO.Directory]::CreateTempSubdirectory('mac-sparkle-check-').FullName
try {
	$fixture = Join-Path $root 'fixture'
	$release = Join-Path $fixture 'Sparkle-2.10.1'
	[void][IO.Directory]::CreateDirectory((Join-Path $release 'bin'))
	[IO.File]::WriteAllText((Join-Path $release 'bin/BinaryDelta'), 'fixture tool')
	[IO.File]::WriteAllText((Join-Path $release 'LICENSE'), 'fixture license')
	$fixtureArchive = Join-Path $root 'test.tar'
	& tar -cf $fixtureArchive -C $fixture .
	if ($LASTEXITCODE -ne 0) { throw '无法创建测试发行包。' }

	$download = @{ Count = 0; ValidDigest = $true }
	function Invoke-WebRequest {
		param($Uri, $OutFile, $TimeoutSec, $MaximumRetryCount, $RetryIntervalSec, $ErrorAction)
		if ($Uri -cne 'https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-2.10.1.tar.xz') {
			throw "非预期下载地址：$Uri"
		}
		$download.Count++
		Copy-Item -LiteralPath $fixtureArchive -Destination $OutFile
	}
	function Get-FileHash {
		param($LiteralPath, $Algorithm)
		if ($Algorithm -cne 'SHA256' -or -not (Test-Path -LiteralPath $LiteralPath -PathType Leaf)) { throw '非预期校验参数。' }
		@{ Hash = if ($download.ValidDigest) { '1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27' } else { 'invalid' } }
	}

	$destination = Join-Path $root 'Library/Application Support/WarrenqF1/Sparkle'
	$tool = Install-MacSparkleRelease -Destination $destination
	if ([IO.File]::ReadAllText($tool) -cne 'fixture tool' -or
		[IO.File]::ReadAllText((Join-Path $destination 'LICENSE')) -cne 'fixture license' -or
		(Install-MacSparkleRelease -Destination $destination) -cne $tool -or $download.Count -ne 1) {
		throw 'Sparkle 未正确解压或复用。'
	}

	$download.ValidDigest = $false
	$invalid = Join-Path (Split-Path -Parent $destination) 'Invalid'
	try {
		Install-MacSparkleRelease -Destination $invalid
		throw '未拒绝校验失败的文件。'
	}
	catch { if ($_.Exception.Message -notlike '*SHA-256 校验失败*') { throw } }
	if ((Test-Path -LiteralPath $invalid) -or (Get-ChildItem -LiteralPath (Split-Path -Parent $destination) -Force -Filter '.sparkle-download-*')) {
		throw '下载失败后留下了安装或暂存文件。'
	}
	Write-Host 'Sparkle 首次下载、解压、复用和完整性检查通过。'
}
finally {
	if ((Resolve-Path -LiteralPath $root).Path -ceq $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
