function Save-MacDmgNotaryCheckpoint {
	param([string]$Path, [System.Collections.IDictionary]$State)

	$temp = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
	try {
		$State | ConvertTo-Json -Compress | Set-Content -LiteralPath $temp -Encoding utf8NoBOM
		[IO.File]::Move($temp, $Path, $true)
	}
	finally {
		[IO.File]::Delete($temp)
	}
}

function New-MacDmgNotaryCheckpoint {
	param([string]$DmgPath, [string]$RootDirectory, [string]$Profile, [string]$Identity, [string]$Bundle, [string]$StagingHash, [ValidateSet('Test','Production')][string]$ArtifactEnvironment = 'Test')

	$directory = Join-Path $RootDirectory ('.mac-notary-' + [guid]::NewGuid().ToString('N'))
	New-Item -ItemType Directory -Path $directory | Out-Null
	$checkpointPath = Join-Path $directory 'resume.json'
	$state = [ordered]@{
		Version = 1
		FileName = [IO.Path]::GetFileName($DmgPath)
		Sha256 = (Get-FileHash -LiteralPath $DmgPath -Algorithm SHA256).Hash
		Profile = $Profile
		Identity = $Identity
		Bundle = $Bundle
		StagingHash = $StagingHash
		ArtifactEnvironment = $ArtifactEnvironment
		SubmissionName = ''
		SubmissionId = ''
		Accepted = $false
	}
	Move-Item -LiteralPath $DmgPath -Destination (Join-Path $directory 'payload.dmg')
	Save-MacDmgNotaryCheckpoint -Path $checkpointPath -State $state
	return $checkpointPath
}

function Find-MacDmgNotarySubmission {
	param([string]$SubmissionName, [string]$Profile)

	$PSNativeCommandUseErrorActionPreference = $false
	$historyOutput = & xcrun notarytool history --keychain-profile $Profile --output-format json 2>&1
	if ($LASTEXITCODE -ne 0) {
		throw "Apple 公证历史查询失败：$($historyOutput -join [Environment]::NewLine)"
	}
	$history = ConvertFrom-Json -InputObject ($historyOutput -join [Environment]::NewLine) -AsHashtable -ErrorAction Stop
	if ($history -isnot [System.Collections.IDictionary] -or $history.history -isnot [array]) {
		throw 'Apple 公证历史返回了无法识别的结果。'
	}
	$matching = @($history.history | Where-Object { $_.name -ceq $SubmissionName })
	if ($matching.Count -gt 1) { throw "Apple 公证历史中存在多个同名记录，无法自动恢复：$SubmissionName" }
	if ($matching.Count -eq 0) { return }
	$id = [guid]::Empty
	if (-not [guid]::TryParseExact([string]$matching[0].id, 'D', [ref]$id) -or $id -eq [guid]::Empty) {
		throw "Apple 公证历史中缺少有效提交 ID：$SubmissionName"
	}
	return $id.ToString('D')
}

function Complete-MacDmgNotarization {
	param(
		[Parameter(Mandatory)][string]$CheckpointPath,
		[string]$OutputDirectory,
		[switch]$RetrySubmission
	)

	$CheckpointPath = [IO.Path]::GetFullPath($CheckpointPath)
	$directory = [IO.DirectoryInfo]::new([IO.Path]::GetDirectoryName($CheckpointPath))
	if ([IO.Path]::GetFileName($CheckpointPath) -cne 'resume.json' -or $directory.Name -cnotmatch '^\.mac-notary-[0-9a-f]{32}$' -or
		-not $directory.Exists -or ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
		throw "无效的 DMG 公证恢复路径：$CheckpointPath"
	}
	if ([string]::IsNullOrWhiteSpace($OutputDirectory)) { $OutputDirectory = Join-Path $directory.Parent.FullName 'output' }
	$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
	$payloadPath = Join-Path $directory.FullName 'payload.dmg'
	$lockPath = Join-Path $directory.FullName 'resume.lock'
	if ((Get-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue).LinkTarget) { throw "公证锁路径是符号链接：$lockPath" }
	$lock = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)

	try {
		foreach ($path in $CheckpointPath, $payloadPath) {
			$item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
			if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
				throw "DMG 公证恢复文件无效：$path"
			}
		}
		$state = Get-Content -LiteralPath $CheckpointPath -Raw | ConvertFrom-Json -AsHashtable -ErrorAction Stop
		$parsedId = [guid]::Empty
		if ($state.Version -ne 1 -or $state.Accepted -isnot [bool] -or
			$state.FileName -cnotmatch '^WarrenqF1-[0-9A-Za-z][0-9A-Za-z.+-]*-osx-(?:arm64|x64)\.dmg$' -or
			$state.Sha256 -notmatch '^[0-9a-f]{64}$' -or [string]::IsNullOrWhiteSpace($state.Profile) -or
			($state.SubmissionName -and $state.SubmissionName -cnotmatch '^submit-[0-9a-f]{32}\.dmg$') -or
			($state.SubmissionId -and (-not $state.SubmissionName -or
				-not [guid]::TryParseExact([string]$state.SubmissionId, 'D', [ref]$parsedId) -or $parsedId -eq [guid]::Empty)) -or
			($state.Accepted -and -not $state.SubmissionId)) { throw "无效的 DMG 公证恢复记录：$CheckpointPath" }
		if ((Get-FileHash -LiteralPath $payloadPath -Algorithm SHA256).Hash -ne $state.Sha256) {
			throw 'DMG 内容已变化，无法使用原提交继续公证。'
		}
		$developerId = '=anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
		Invoke-NativeCommand -Name 'codesign' -Arguments @('--verify', '--strict', '-R', $developerId, $payloadPath)

		if ($state.SubmissionName -and -not $state.SubmissionId) {
			$state.SubmissionId = Find-MacDmgNotarySubmission -SubmissionName $state.SubmissionName -Profile $state.Profile
			if ($state.SubmissionId) { Save-MacDmgNotaryCheckpoint -Path $CheckpointPath -State $state }
			elseif (-not $RetrySubmission) {
				throw "Apple 历史中暂未找到提交 $($state.SubmissionName)。请稍后恢复；确认需要重传时，可显式添加 -RetryDmgSubmission。"
			}
		}

		if (-not $state.SubmissionId) {
			$state.SubmissionName = 'submit-' + [guid]::NewGuid().ToString('N') + '.dmg'
			$submissionPath = Join-Path $directory.FullName $state.SubmissionName
			Invoke-NativeCommand -Name 'ln' -Arguments @($payloadPath, $submissionPath)
			try {
				Save-MacDmgNotaryCheckpoint -Path $CheckpointPath -State $state
				Write-Host "DMG 公证提交文件名：$($state.SubmissionName)"
				try { $state.SubmissionId = Start-MacNotarySubmission -Path $submissionPath -Description 'macOS DMG' -Profile $state.Profile }
				catch {
					$submitError = $_
					try { $state.SubmissionId = Find-MacDmgNotarySubmission -SubmissionName $state.SubmissionName -Profile $state.Profile }
					catch { Write-Warning "暂时无法从 Apple 历史恢复提交：$($_.Exception.Message)" }
					if (-not $state.SubmissionId) { throw $submitError }
				}
				Save-MacDmgNotaryCheckpoint -Path $CheckpointPath -State $state
			}
			finally {
				[IO.File]::Delete($submissionPath)
			}
		}

		if (-not $state.Accepted) {
			Wait-MacNotarySubmission -Id $state.SubmissionId -Description 'macOS DMG' -Profile $state.Profile
			$state.Accepted = $true
			Save-MacDmgNotaryCheckpoint -Path $CheckpointPath -State $state
		}

		# 装订可能改写 DMG。操作副本，以便下次仍可验证原始提交的 SHA256。
		New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
		$finalPath = Join-Path $OutputDirectory $state.FileName
		$staplePath = Join-Path $OutputDirectory ('.mac-notary-staple-' + [guid]::NewGuid().ToString('N') + '.dmg')
		try {
			Copy-Item -LiteralPath $payloadPath -Destination $staplePath
			Invoke-StapleWithRetry -Path $staplePath
			Invoke-NativeCommand -Name 'xcrun' -Arguments @('stapler', 'validate', $staplePath)
			Invoke-NativeCommand -Name 'codesign' -Arguments @('--verify', '--strict', '-R', $developerId, $staplePath)
			[IO.File]::Move($staplePath, $finalPath, $true)
		}
		finally {
			[IO.File]::Delete($staplePath)
		}
	}
	catch {
		Write-Host "已保留签名 DMG 和公证恢复记录：$CheckpointPath"
		Write-Host "继续公证：请向 package-mac.ps1 传入 -ResumeDmgNotarization '$CheckpointPath' -OutputDirectory '$OutputDirectory'"
		throw
	}
	finally {
		$lock.Dispose()
	}

	# 仅移除该操作创建的文件，绝不递归清理所选目录。
	try {
		[IO.File]::Delete($CheckpointPath)
		[IO.File]::Delete($payloadPath)
		[IO.File]::Delete($lockPath)
		foreach ($link in Get-ChildItem -LiteralPath $directory.FullName -File -Filter 'submit-*.dmg' -Force) {
			if ($link.Name -cmatch '^submit-[0-9a-f]{32}\.dmg$') { [IO.File]::Delete($link.FullName) }
		}
		$directory.Delete()
	}
	catch { Write-Warning "已生成 DMG，但无法清理公证恢复目录：$($directory.FullName)" }
	Write-Host "macOS 安装包生成完成：$finalPath"
}
