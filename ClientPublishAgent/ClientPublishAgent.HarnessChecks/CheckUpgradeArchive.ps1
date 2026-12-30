$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$desktop = Join-Path (Split-Path $PSScriptRoot) 'ClientPublishAgent/Scripts/Desktop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('archive test ' + [guid]::NewGuid().ToString('N'))
$token = $env:ARTIFACTORY_API_TOKEN
$env:ARTIFACTORY_API_TOKEN = 'fixture-only'
$listener = [Net.HttpListener]::new()
try {
	[void][IO.Directory]::CreateDirectory($root)
	$port = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
	$port.Start()
	$local = 'http://127.0.0.1:' + $port.LocalEndpoint.Port
	$port.Stop()
	$listener.Prefixes.Add("$local/")
	$listener.Start()
	$script = Join-Path $root 'publish-upgrade-archive.ps1'
	$source = [IO.File]::ReadAllText((Join-Path $desktop 'publish-upgrade-archive.ps1'))
	$source = $source.Replace('https://repo.gildata.com:443', $local)
	if (!$source.Contains("$local/artifactory") -or $source.Contains('repo.gildata.com')) { throw 'Invalid test endpoint' }
	$source = $source.Replace('function Get-UpgradeBuildDay {', 'function Get-UpgradeBuildDay { return [IO.File]::ReadAllText((Join-Path $PSScriptRoot "day"))')
	$clock = Join-Path $root 'day'
	[IO.File]::WriteAllText($script, $source, [Text.UTF8Encoding]::new($true))
	Copy-Item (Join-Path $desktop 'publish-openclaw.ps1') $root
	Copy-Item (Join-Path $desktop 'publish-root-config.ps1') $root
	Add-Content -LiteralPath (Join-Path $root 'publish-openclaw.ps1') -Value @'

function codesign {
	if ($args[0] -ne '--verify' -or $args[3] -notlike '=anchor apple generic*' -or $args[-1] -notlike '*.dmg') { throw 'Unexpected codesign arguments' }
	$global:LASTEXITCODE = [int][IO.File]::Exists((Join-Path $PSScriptRoot 'bad-signature'))
}
function xcrun {
	if ($args[0] -ne 'stapler' -or $args[1] -ne 'validate' -or $args[-1] -notlike '*app_v*.dmg') { throw 'Unexpected stapler arguments' }
	$global:LASTEXITCODE = [int][IO.File]::Exists((Join-Path $PSScriptRoot 'bad-ticket'))
}
'@
	function Test-Exchange($Params, $Responses, $Build = '202612.25.000', $ExpectedError = '') {
		$shell = [PowerShell]::Create()
		$destination = "Release_local/WarrenqF1/$updates/$rid"
		$storage = "/artifactory/api/storage/$destination"
		$payload = "/artifactory/$destination/$Build/$rid-1.0.3.zip"
		try {
			[void]$shell.AddCommand($script).AddParameters($Params)
			$job = $shell.BeginInvoke()
			foreach ($event in $Responses) {
				$request = $listener.GetContextAsync()
				for ($i=0; $i -lt 300 -and !$job.IsCompleted -and !$request.IsCompleted; $i++) { Start-Sleep -Milliseconds 50 }
				if (!$request.IsCompleted) { throw "Request missing: $($shell.Streams.Error) $($shell.InvocationStateInfo.Reason)" }
				$ctx = $request.Result
				$req = $ctx.Request
				try {
					if ($req.Headers['X-JFrog-Art-Api'] -ne 'fixture-only') { throw 'Wrong auth' }
					if ($event -in 'missing','list','empty','uploaded','limit','denied','yesterday') {
						$expected = if ($event -in 'empty','uploaded') { "$storage/$Build" } else { $storage }
						if ($req.HttpMethod -ne 'GET' -or $req.RawUrl -cne $expected) { throw "错误的查询地址 $($req.RawUrl)" }
						if ($event -eq 'missing') { $ctx.Response.StatusCode = 404; continue }
						if ($event -eq 'denied') { $ctx.Response.StatusCode = 403; continue }
						$children = @(switch ($event) {
							'uploaded' { @{uri="/$rid-1.0.3.zip"; folder=$false} }
							'limit' { @{uri='/202612.25.999'; folder=$true} }
							'yesterday' { @{uri='/202612.24.999'; folder=$true} }
							'list' {
								foreach ($n in '202612.25.009','202612.25.000','202612.24.978','202612.25.999.tmp','202612.25.10') {
									@{uri="/$n";folder=$true}
								}
								@{uri='/202612.25.888'; folder=$false}
							}
						})
						$body = [Text.Encoding]::UTF8.GetBytes((@{children=$children} | ConvertTo-Json -Depth 4))
						$ctx.Response.ContentType = 'application/json'
						$ctx.Response.OutputStream.Write($body,0,$body.Length)
						continue
					}
					if ($req.HttpMethod -eq 'PUT' -and $req.RawUrl.EndsWith('/')) { throw '禁止预先创建制品目录' }
					if ($event -eq 'head-denied') {
						if ($req.HttpMethod -ne 'HEAD' -or $req.RawUrl -cne $payload) { throw 'Expected HEAD for permission check' }
						$ctx.Response.StatusCode = 403
						continue
					}
					$code = [int]$event
					if ($req.RawUrl -cne $payload) { throw "错误的 ZIP 地址 $($req.RawUrl)" }
					if ($code -in 404,200) {
						if ($req.HttpMethod -ne 'HEAD') { throw 'Expected HEAD' }
						if ($code -eq 200) { $ctx.Response.Headers['X-Checksum-Sha256'] = (Get-FileHash $zip).Hash }
					} else {
						if ($req.HttpMethod -ne 'PUT' -or $req.Headers['If-None-Match'] -ne '*' -or $req.ContentType -ne 'application/zip') { throw 'Expected ZIP PUT' }
						$hash = (Get-FileHash -InputStream $req.InputStream -Algorithm SHA256).Hash
						if ($hash -ne $req.Headers['X-Checksum-Sha256'] -or $hash -ne (Get-FileHash $zip).Hash) { throw 'Content mismatch' }
						$ctx.Response.Headers['X-Checksum-Sha256'] = $hash
						if ($code -eq 403) {
							$body = [Text.Encoding]::UTF8.GetBytes('{"errors":[{"status":403,"message":"deploy denied fixture-only"}]}')
							$ctx.Response.ContentType = 'application/json'
							$ctx.Response.ContentLength64 = $body.Length
						}
						if ($code -eq 201) {
							$body = [Text.Encoding]::UTF8.GetBytes((@{ checksums = @{ sha256 = $hash } } | ConvertTo-Json))
							$ctx.Response.ContentType = 'application/json'
							$ctx.Response.ContentLength64 = $body.Length
						}
					}
					$ctx.Response.StatusCode = $code
					if ($code -in 201,403) { $ctx.Response.OutputStream.Write($body, 0, $body.Length) }
				} finally { $ctx.Response.Close() }
			}
			if (!$job.AsyncWaitHandle.WaitOne(8000)) { throw 'Unexpected additional requests' }
			try { $shell.EndInvoke($job) | Out-Null } catch { if ($ExpectedError -and $_ -match $ExpectedError) { return }; throw }
			if ($ExpectedError) { throw "没有报告预期错误 $ExpectedError" }
			if ($shell.HadErrors) { throw "$($shell.Streams.Error)" }
		} finally { $shell.Dispose() }
	}

	foreach ($channel in 'stable','beta') {
	$updates = if ($channel -eq 'beta') { 'Updates-Beta' } else { 'Updates' }
	$project = if ($channel -eq 'beta') { 'WarrenqF1-Beta' } else { 'WarrenqF1' }
	foreach ($rid in 'win-x64','win-arm64','linux-arm64','linux-x64','osx-arm64','osx-x64') {
		$target = Join-Path $root "$project/$rid"
		$patches = Join-Path $target 'OutputPatchPackage'
		[void][IO.Directory]::CreateDirectory($patches)
		$zip = Join-Path $patches "$rid-1.0.3.zip"
		$pending = Join-Path $patches ".$rid.upload.json"
		$mac = $rid.StartsWith('osx-')
		$feed = if ($mac) { 'mac_app_update.json' } else { 'oss_config.json' }
		$packet = if ($mac) { 'app_v1.0.2_to_v1.0.3.dmg' } else { 'patch_v1.0.2_to_v1.0.3' }
		$file = if ($mac) { $packet } else { "$packet.zip" }
		$expected = @($feed,$file)
		if (!$mac) {
			$expected += 'full_v1.0.3.zip'
			$old = Join-Path $target 'OldRelease'
			[void][IO.Directory]::CreateDirectory((Join-Path $old 'update'))
			Set-Content (Join-Path $old 'generalupdate.manifest.json') '{"clientVersion":"1.0.3","mainAppName":"main","updateAppName":"updater"}'
			Set-Content (Join-Path $old 'update-settings.json') '{}'
			if ($channel -eq 'beta') {
				Set-Content (Join-Path $old 'generalupdate.manifest.json') '{"channel":"beta","clientVersion":"1.0.3","mainAppName":"main","updateAppName":"updater"}'
				Set-Content (Join-Path $old 'update-settings.json') '{"Channel":"beta"}'
			}
			Set-Content (Join-Path $old 'main') 'new main'
			Set-Content (Join-Path $old 'update/updater') 'new updater'
		}
		Set-Content (Join-Path $patches $file) "test payload $rid"
		$baseUrl = if ($mac -and $channel -eq 'stable') { "https://ufe.gildata.com/warrenqf1-updates/$rid" } else { "https://example.test/$rid" }
		$record = @{ Version='1.0.3'; PacketName=$packet; Url="$baseUrl/$file"; Hash=(Get-FileHash (Join-Path $patches $file)).Hash }
		$record.IsMandatory = $channel -eq 'beta'
		$record.Description = "批量上传研报`n支持对比多家公司"
		if ($rid -eq 'osx-arm64') {
			$delta = Join-Path $patches 'delta'
			Set-Content $delta 'delta contents'
			$deltaHash = (Get-FileHash $delta).Hash.ToLowerInvariant()
			$name = "delta_v1.0.2_to_v1.0.3-$deltaHash.delta.dmg"
			Move-Item -LiteralPath $delta -Destination (Join-Path $patches $name)
			$record.Delta = @{ FromVersion='1.0.2'; Hash=$deltaHash; Url="$baseUrl/$name" }
			$expected += $name
		}
		if ($channel -eq 'stable') {
			$expected = @($expected | Where-Object { $_ -ne $feed }) + @($feed)
			if ($mac) { $expected += 'oss_config.json' }
		}
		$prior = @{Version='1.0.2'}
		if ($mac -and $channel -eq 'stable') {
			Set-Content (Join-Path $patches 'previous.delta.dmg') 'previous'
			$prior.Delta = @{ FromVersion='1.0.0'; Url="$baseUrl/previous.delta.dmg"; Hash=(Get-FileHash (Join-Path $patches 'previous.delta.dmg')).Hash }
		}
		@($prior,$record) | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $patches $feed)
		Set-Content (Join-Path $patches 'patch_v1.0.1_to_v1.0.2.zip') 'old'
		Set-Content (Join-Path $patches 'secret.txt') 'excluded'
		$params = @{RootDirectory=$target; RuntimeIdentifier=$rid; CurrentVersion='1.0.2'; NextVersion='1.0.3'}
		if ($channel -eq 'beta') { $params.Beta = $true }
		$retry = @{RootDirectory=$target; RuntimeIdentifier=$rid; Retry=$true}
		[IO.File]::WriteAllText($clock, '202612.25')
		if ($rid -eq 'win-x64') {
			Test-Exchange $params @('list',404,403) '202612.25.010' "PUT 上传 ZIP 失败 HTTP 403.*Release_local/WarrenqF1/$updates/$rid/.*deploy denied \[已隐藏\]"
			if ((Get-Content $pending -Raw | ConvertFrom-Json).UploadBuild -cne '202612.25.010') { throw '未保存补传编号' }
			# 错误复制了另一渠道的完整任务（含正确摘要），仍应在请求仓库之前拒绝。
			$wrongRoot = Join-Path $root "other/$rid"
			$wrong = [IO.Directory]::CreateDirectory((Join-Path $wrongRoot 'OutputPatchPackage')).FullName
			$copy = Get-Content -LiteralPath $pending -Raw | ConvertFrom-Json
			Copy-Item -LiteralPath $zip -Destination $wrong -Force
			$wrongState = Join-Path $wrong ".$rid.upload.json"
			$copy.Beta = 'false'
			$copy | ConvertTo-Json | Set-Content -LiteralPath $wrongState
			try { & $script -RootDirectory $wrongRoot -RuntimeIdentifier $rid -Retry; throw '接受了非布尔渠道。' }
			catch { if ($_ -notmatch '渠道字段无效') { throw } }
			$copy.PSObject.Properties.Remove('Beta')
			if ($channel -eq 'beta') {
				$copy | ConvertTo-Json | Set-Content -LiteralPath $wrongState
				try { & $script -RootDirectory $wrongRoot -RuntimeIdentifier $rid -Retry; throw '错把测试归档补传到正式渠道。' }
				catch { if ($_ -notmatch '发布渠道与 stable 不一致') { throw } }
			} else {
				# 旧版正式记录没有 Beta 字段，仍能沿用原构建号补传。
				$copy.PSObject.Properties.Remove('UploadDestination')
				$copy | ConvertTo-Json | Set-Content -LiteralPath $pending
			}
			$time = (Get-Item $zip).LastWriteTimeUtc
			[IO.File]::WriteAllText($clock, '202612.26')
			Test-Exchange $retry @('empty',404,503,'uploaded',200) '202612.25.010'
			if ((Get-Item $zip).LastWriteTimeUtc -ne $time) { throw 'Rebuilt archive during retry' }
		} elseif ($rid -eq 'win-arm64') {
			Test-Exchange $params @('missing','head-denied') -ExpectedError 'HEAD 检查同名 ZIP 失败 HTTP 403.*未发送 ZIP'
			Test-Exchange $retry @('empty',404,201)
		} elseif ($rid -eq 'linux-x64') {
			Test-Exchange $params @('missing',404,412,'uploaded',200)
		} elseif ($rid -eq 'linux-arm64') {
			Test-Exchange $params @('denied') -ExpectedError 'HTTP 403'
			if ($channel -eq 'beta') {
				# 旧目录的待上传编号不适用于新路径，补传时从新目录重新查询分配。
				$legacy = Get-Content -LiteralPath $pending -Raw | ConvertFrom-Json
				$legacy | Add-Member -NotePropertyName UploadBuild -NotePropertyValue '202612.24.007'
				$legacy | Add-Member -NotePropertyName UploadDestination -NotePropertyValue "$local/artifactory/Release_local/WarrenqF1-Beta/Updates/$rid"
				$legacy | ConvertTo-Json | Set-Content -LiteralPath $pending
			}
			Test-Exchange $retry @('limit') -ExpectedError '编号已用完'
			Test-Exchange $retry @('yesterday',404,201)
		} elseif ($mac -and $channel -eq 'stable') {
			Test-Exchange $params @('denied') -ExpectedError 'HTTP 403'
			# 模拟旧工具封存的单清单生产包，摘要正确也不允许发往制品库。
			$originalZip = [IO.File]::ReadAllBytes($zip)
			$originalState = [IO.File]::ReadAllText($pending)
			$legacy = $originalState | ConvertFrom-Json
			$single = [IO.Compression.ZipFile]::Open($zip, [IO.Compression.ZipArchiveMode]::Update)
			try { $single.GetEntry('oss_config.json').Delete() } finally { $single.Dispose() }
			$legacy.Hash = (Get-FileHash $zip).Hash.ToLowerInvariant()
			foreach ($format in 'dmg','plan-v2') {
				$legacy.Format = $format
				$legacy | ConvertTo-Json | Set-Content -LiteralPath $pending
				Test-Exchange $retry @() -ExpectedError '旧单清单包需重新打包.*oss_config.json'
			}
			[IO.File]::WriteAllBytes($zip, $originalZip)
			[IO.File]::WriteAllText($pending, $originalState)
			Test-Exchange $retry @('missing',404,201)
		} else { Test-Exchange $params @('missing',404,201) }
		if (Test-Path $pending) { throw 'Retry marker not cleared' }
		$archive = [IO.Compression.ZipFile]::OpenRead($zip)
		try {
			if (($archive.Entries.FullName -join ',') -cne ($expected -join ',')) { throw "Unexpected archive entries for $rid" }
			$reader = [IO.StreamReader]::new($archive.GetEntry($feed).Open())
			try { $delivery = @($reader.ReadToEnd() | ConvertFrom-Json) } finally { $reader.Dispose() }
			if ($delivery.Count -ne 1 -or $delivery[0].Version -ne '1.0.3' -or (!$mac -and $delivery[0].PacketName -ne 'full_v1.0.3')) { throw '错误的交付清单' }
			if (($delivery[0].Channel -ceq 'beta') -ne ($channel -eq 'beta')) { throw '交付清单的渠道错误。' }
			if ($delivery[0].IsMandatory -isnot [bool] -or $delivery[0].IsMandatory -ne $record.IsMandatory -or
				$delivery[0].Description -cne $record.Description -or $delivery[0].LastMandatoryVersion -cne '1.0.2') {
				throw '交付清单缺少升级类型、简介或历史强制版本。'
			}
			if ($mac -and $channel -eq 'stable') {
				# 模拟生产运维直接解压，不经过任何发布脚本。
				$live = Join-Path $target 'unpacked'
				[IO.Compression.ZipFile]::ExtractToDirectory($zip,$live)
				$mainHash = (Get-FileHash -LiteralPath (Join-Path $live 'oss_config.json')).Hash
				if ($mainHash -cne (Get-FileHash -LiteralPath (Join-Path $live 'mac_app_update.json')).Hash) { throw '新旧清单字节不一致。' }
				foreach ($asset in @($delivery[0]) + @($delivery[0].Delta) + @($delivery[0].Deltas)) {
					if (!$asset) { continue }
					$localFile = Join-Path $live ([IO.Path]::GetFileName(([uri]$asset.Url).AbsolutePath))
					if ((Get-FileHash -LiteralPath $localFile).Hash -ne $asset.Hash -or [IO.FileInfo]::new($localFile).Length -ne $asset.Size) { throw '解压后找不到匹配的升级文件。' }
				}
			}
			foreach ($entry in $archive.Entries) {
				if ($entry.FullName -in $feed,'oss_config.json') { continue }
				$stream = $entry.Open()
				try {
					if ((Get-FileHash -InputStream $stream).Hash -ne (Get-FileHash (Join-Path $patches $entry.FullName)).Hash) { throw 'ZIP entry mismatch' }
				} finally { $stream.Dispose() }
			}
		} finally { $archive.Dispose() }
		Write-Host "PASS $channel $rid"
	}
	}
	Set-Content (Join-Path $root 'bad-signature') 'invalid'
	try { & $script @params; throw 'Invalid signature allowed' } catch { if ($_ -notmatch 'Developer ID') { throw } }
	Remove-Item -LiteralPath (Join-Path $root 'bad-signature')
	Set-Content (Join-Path $root 'bad-ticket') 'invalid'
	try { & $script @retry; throw 'Invalid ticket allowed' } catch { if ($_ -notmatch '公证票据无效') { throw } }
	Remove-Item -LiteralPath (Join-Path $root 'bad-ticket')
	Set-Content (Join-Path $patches $file) 'tampered'
	try { & $script @retry; throw 'Invalid hash allowed' } catch { if ($_ -notmatch 'SHA-256') { throw } }
	Write-Host 'Archive and upload checks passed'
} finally {
	$listener.Close()
	$env:ARTIFACTORY_API_TOKEN = $token
	if ([IO.Directory]::Exists($root) -and (Resolve-Path -LiteralPath $root).Path -eq [IO.Path]::GetFullPath($root)) {
		Remove-Item -LiteralPath $root -Recurse -Force
	}
}
