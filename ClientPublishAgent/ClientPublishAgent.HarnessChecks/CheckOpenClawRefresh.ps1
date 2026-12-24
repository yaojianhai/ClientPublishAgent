$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'ClientPublishAgent\Scripts\Desktop\publish-openclaw.ps1')
$root = Join-Path ([IO.Path]::GetTempPath()) ('openclaw-refresh-' + [guid]::NewGuid().ToString('N'))
try {
	$fixture = Join-Path $root 'fixture'
	$package = Join-Path $fixture 'package'
	$artifact = Join-Path $root 'output\OpenClaw'
	$runtime = if ($IsWindows) { 'win-x64' } elseif ($IsMacOS) { 'osx-x64' } else { 'linux-x64' }
	$publish = Join-Path $root "output/$runtime/StagingRelease"
	$service = Join-Path $publish 'WarrenqAIEngine\warrenqai'
	New-Item -ItemType Directory -Force -Path (Join-Path $package 'dist'), $artifact, $publish | Out-Null
	Set-Content -LiteralPath (Join-Path $package 'dist\index.js') -Value 'fixture'
	Set-Content -LiteralPath (Join-Path $package 'wqfaos.mjs') -Value 'fixture'
	$fixtureArchive = Join-Path $root 'fixture.tgz'
	& tar -czf $fixtureArchive -C $fixture package
	if ($LASTEXITCODE -ne 0) { throw 'Failed to create fixture archive.' }
	$fakeSevenZip = Join-Path $root 'fake-7zip.ps1'
	Set-Content -LiteralPath $fakeSevenZip -Value 'param($action, $outputPath) if ($action -eq "a") { Add-Content (Join-Path $PSScriptRoot "compressions") "compress"; Set-Content -LiteralPath $outputPath -Value "fixture" }; $global:LASTEXITCODE = 0'
	$fakeCurl = Join-Path $root 'fake-curl.ps1'
	Set-Content -LiteralPath $fakeCurl -Value '[Console]::Error.WriteLine("curl: (22) The requested URL returned error: 403"); $global:LASTEXITCODE = 22'
	try {
		Download-OpenClawArtifact -Url 'https://example.test/artifact' -DestinationPath (Join-Path $root 'download') -ApiToken 'private-fixture-token' -CurlExecutable $fakeCurl
		throw 'A failed download unexpectedly succeeded.'
	} catch {
		if ($_.Exception.Message -notmatch 'curl 退出代码：22' -or $_.Exception.Message -match 'private-fixture-token') { throw }
	}
	function Get-OpenClaw7ZipExecutable { return $fakeSevenZip }
	function Get-OpenClawApiToken { return 'fixture-token' }
	function Read-Host { param($Prompt) throw "Unexpected download prompt: $Prompt" }
	$script:urls = @()
	function Download-OpenClawArtifact {
		param($Url, $DestinationPath, $ApiToken, $CurlExecutable)
		$script:downloads += [IO.Path]::GetFileName($DestinationPath)
		$script:urls += $Url
		if ($Url -like '*/Release_local/*' -and $DestinationPath.EndsWith('.7z')) {
			Set-Content -LiteralPath $DestinationPath -Value 'production-node'
			return
		}
		if ($DestinationPath.EndsWith('.tgz')) { Copy-Item -LiteralPath $fixtureArchive -Destination $DestinationPath -Force }
		else { Set-Content -LiteralPath $DestinationPath -Value 'downloaded-node' }
	}
	$open = Join-Path $artifact 'openclaw-release.tgz'
	$node = Join-Path $artifact 'node_modules.7z'
	Copy-Item -LiteralPath $fixtureArchive -Destination $open
	Set-Content -LiteralPath $node -Value 'cached-node'
	if (Should-Download-OpenClawArtifact -ArchivePath $open -Redownload $false) { throw 'Legacy cache reuse changed.' }
	$cacheDecision = @(Should-Download-OpenClawArtifact -ArchivePath $open -Redownload $false 6>&1)
	if (($cacheDecision -join ' ') -notmatch '使用已有压缩包' -or $cacheDecision[-1] -ne $false) { throw 'Cache reuse decision was not logged.' }
	$refreshDecision = @(Should-Download-OpenClawArtifact -ArchivePath $open -Redownload $true 6>&1)
	if (($refreshDecision -join ' ') -notmatch '下载参数指定重新下载' -or $refreshDecision[-1] -ne $true) { throw 'Refresh decision was not logged.' }
	foreach ($rid in 'win-x64', 'win-arm64', 'osx-x64', 'osx-arm64', 'linux-x64', 'linux-arm64') {
		if ((Get-OpenClawArtifactDirectory (Join-Path $root "output/$rid/")) -ne $artifact) { throw "Unexpected shared cache for $rid" }
	}
	foreach ($case in @(
		@{ Open = $false; Node = $false; Expected = @() },
		@{ Open = $true; Node = $false; Expected = @('openclaw-release.tgz') },
		@{ Open = $false; Node = $true; Expected = @('node_modules.7z') },
		@{ Open = $true; Node = $true; Expected = @('openclaw-release.tgz', 'node_modules.7z') }
	)) {
		$script:downloads = @()
		Install-OpenClawRuntime -PublishDirectory $publish -AiServiceDirectory $service -RuntimeIdentifier $runtime -RefreshOpenClaw $case.Open -RefreshNodeModules $case.Node
		if (($script:downloads -join ',') -ne ($case.Expected -join ',')) { throw "Unexpected downloads: $($script:downloads -join ',')" }
		foreach ($name in @('wqfaos.mjs', 'dist.7z', 'node_modules.7z')) {
			if (-not (Test-Path -LiteralPath (Join-Path $service $name) -PathType Leaf)) { throw "Missing packaged artifact: $name" }
		}
	}
	Remove-Item -LiteralPath $open
	$missingDecision = @(Should-Download-OpenClawArtifact -ArchivePath $open -Redownload $false 6>&1)
	if (($missingDecision -join ' ') -notmatch '缓存不存在' -or $missingDecision[-1] -ne $true) { throw 'Missing-cache decision was not logged.' }
	if (-not (Should-Download-OpenClawArtifact -ArchivePath $open -Redownload $false)) { throw 'Legacy missing-cache behavior changed.' }
	$script:downloads = @()
	Install-OpenClawRuntime -PublishDirectory $publish -AiServiceDirectory $service -RuntimeIdentifier $runtime -RefreshOpenClaw $false -RefreshNodeModules $false
	if (($script:downloads -join ',') -ne 'openclaw-release.tgz') { throw 'Missing OpenClaw was not downloaded automatically.' }
	Remove-Item -LiteralPath $node
	$script:downloads = @()
	Install-OpenClawRuntime -PublishDirectory $publish -AiServiceDirectory $service -RuntimeIdentifier $runtime -RefreshOpenClaw $false -RefreshNodeModules $false
	if (($script:downloads -join ',') -ne 'node_modules.7z') { throw 'Missing node_modules was not downloaded automatically.' }
	Remove-Item -LiteralPath $open, $node
	$script:downloads = @()
	Install-OpenClawRuntime -PublishDirectory $publish -AiServiceDirectory $service -RuntimeIdentifier $runtime -RefreshOpenClaw $false -RefreshNodeModules $false
	if (($script:downloads -join ',') -ne 'openclaw-release.tgz,node_modules.7z') { throw 'Both missing artifacts were not downloaded automatically.' }
	$otherPublish = Join-Path $root "output/$($runtime.Replace('x64','arm64'))/StagingRelease"
	$otherService = Join-Path $otherPublish 'WarrenqAIEngine/warrenqai'
	$script:downloads = @()
	Install-OpenClawRuntime -PublishDirectory $otherPublish -AiServiceDirectory $otherService -RuntimeIdentifier ($runtime.Replace('x64','arm64'))
	if ($script:downloads.Count -ne 0 -or (Test-Path (Join-Path (Split-Path $otherPublish) 'OpenClaw'))) { throw 'Single arm64 run did not reuse x64 downloads.' }
	Install-OpenClawRuntime -PublishDirectory $otherPublish -AiServiceDirectory $otherService -RuntimeIdentifier ($runtime.Replace('x64','arm64')) -PreparedArtifactDirectory $artifact
	if ($script:downloads.Count -ne 0 -or
		-not (Test-Path -LiteralPath (Join-Path $otherService 'dist.7z')) -or
		-not (Test-Path -LiteralPath (Join-Path $otherService 'node_modules.7z')) -or
		-not (Test-Path -LiteralPath (Join-Path $service 'dist.7z'))) { throw '共享缓存安装未隔离两个架构的发布目录。' }
	$script:downloads = @()
	Install-OpenClawRuntime -PublishDirectory $publish -AiServiceDirectory $service -RuntimeIdentifier $runtime
	if ($script:downloads.Count -ne 0) { throw 'Default invocation did not reuse cached archives.' }
	[IO.File]::WriteAllBytes($node, [byte[]]@())
	Install-OpenClawRuntime -PublishDirectory $publish -AiServiceDirectory $service -RuntimeIdentifier $runtime
	if (($script:downloads -join ',') -ne 'node_modules.7z') { throw 'Default invocation did not replace only the empty archive.' }
	$script:downloads = @()
	Install-OpenClawRuntime -PublishDirectory $publish -AiServiceDirectory $service -RuntimeIdentifier $runtime -DownloadOpenClaw $false -DownloadNodeModules $false
	if ($script:downloads.Count -ne 0) { throw 'Legacy explicit download behavior changed.' }
	if (@(Get-Content (Join-Path $root 'compressions')).Count -ne 1) { throw 'Unchanged archive was recompressed.' }
	Set-Content -LiteralPath (Join-Path $artifact 'prepared/package/dist.7z') 'corrupt'
	Install-OpenClawRuntime -PublishDirectory $publish -AiServiceDirectory $service -RuntimeIdentifier $runtime
	if (@(Get-Content (Join-Path $root 'compressions')).Count -ne 2) { throw 'Corrupt cache was reused.' }
	Set-Content (Join-Path $package 'dist/index.js') 'new source'
	& tar -czf $open -C $fixture package
	Install-OpenClawRuntime -PublishDirectory $publish -AiServiceDirectory $service -RuntimeIdentifier $runtime
	if (@(Get-Content (Join-Path $root 'compressions')).Count -ne 3) { throw 'Changed source was not recompressed.' }

	$repo = 'https://repo.gildata.com/artifactory'
	$expectedTest = @("$repo/Test_local/ai-data-agent/openclaw/openclaw-release.tgz", "$repo/Test_local/ai-data-agent/node_modules/node_modules.7z")
	if (Compare-Object $expectedTest @($script:urls | Sort-Object -Unique) -CaseSensitive) { throw 'Test URLs changed.' }

	$production = Join-Path $artifact 'Production'
	$script:urls = @()
	$testNode = [IO.File]::ReadAllText($node)
	$testTree = Get-OpenClawTreeHash (Join-Path $artifact 'prepared')
	$prodArgs = @{ PublishDirectory=$publish; AiServiceDirectory=$service; RuntimeIdentifier=$runtime; ArtifactEnvironment='Production' }
	Install-OpenClawRuntime @prodArgs
	$expectedProd = @("$repo/Release_local/ai-data-agent/openclaw/openclaw-master.tgz", "$repo/Release_local/ai-data-agent/node_modules/node_modules.7z")
	if (($script:urls -join ',') -cne ($expectedProd -join ',')) { throw "Wrong production downloads: $script:urls" }
	if (!(Test-Path -LiteralPath (Join-Path $production 'openclaw-master.tgz')) -or
		!(Test-Path -LiteralPath (Join-Path $production 'prepared/package/dist.7z')) -or
		[IO.File]::ReadAllText((Join-Path $service 'node_modules.7z')).Trim() -cne 'production-node') { throw 'Production cache not used.' }
	$script:urls = @()
	Install-OpenClawRuntime @prodArgs -PreparedArtifactDirectory $production
	Install-OpenClawRuntime @prodArgs -RefreshOpenClaw $false -RefreshNodeModules $true
	if (($script:urls -join ',') -cne $expectedProd[1]) { throw 'Production selective refresh failed.' }
	try { Install-OpenClawRuntime @prodArgs -PreparedArtifactDirectory $artifact; throw 'Accepted test cache for production.' }
	catch { if ($_.Exception.Message -notmatch '共享依赖目录与所选环境') { throw } }
	$script:downloads = @()
	Install-OpenClawRuntime -PublishDirectory $publish -AiServiceDirectory $service -RuntimeIdentifier $runtime
	if ($script:downloads.Count -or [IO.File]::ReadAllText((Join-Path $service 'node_modules.7z')) -cne $testNode -or
		(Get-OpenClawTreeHash (Join-Path $artifact 'prepared')) -cne $testTree) { throw 'Production changed the test cache.' }

	$shared = Join-Path $root 'migration test/OpenClaw'
	$oldWin = Join-Path $root 'migration test/win-x64/OpenClaw'
	$oldMac = Join-Path $root 'migration test/osx-arm64/OpenClaw'
	$oldLinux = Join-Path $root 'migration test/linux-x64/OpenClaw'
	New-Item -ItemType Directory -Path $shared, $oldWin, $oldMac, $oldLinux -Force | Out-Null
	$tgz = 'openclaw-release.tgz'
	$modules = 'node_modules.7z'
	[IO.File]::WriteAllText((Join-Path $shared $modules), '')
	[IO.File]::WriteAllText((Join-Path $oldWin $tgz), 'old')
	[IO.File]::SetLastWriteTimeUtc((Join-Path $oldWin $tgz), [DateTime]::UtcNow.AddDays(-1))
	[IO.File]::WriteAllText((Join-Path $oldMac $tgz), 'new')
	[IO.File]::WriteAllText((Join-Path $oldLinux $tgz), '')
	[IO.File]::WriteAllText((Join-Path $oldLinux $modules), 'linux')
	Sync-OpenClawArchives $shared
	if ($script:downloads.Count -ne 0 -or [IO.File]::ReadAllText((Join-Path $shared $tgz)) -ne 'new' -or
		[IO.File]::ReadAllText((Join-Path $shared $modules)) -ne 'linux' -or
		[IO.File]::ReadAllText((Join-Path $oldMac $tgz)) -ne 'new') { throw 'Migration did not reuse the newest nonempty archives independently.' }
	[IO.File]::WriteAllText((Join-Path $oldMac $tgz), 'changed')
	Sync-OpenClawArchives $shared $false $true
	if (($script:downloads -join ',') -ne $modules -or [IO.File]::ReadAllText((Join-Path $shared $tgz)) -ne 'new' -or
		[IO.File]::ReadAllText((Join-Path $oldLinux $modules)) -ne 'linux') { throw 'Refresh must only update the selected shared file.' }
	Write-Host 'OpenClaw cache and download policy checks passed.'
} finally {
	if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
