function Get-WindowsRetryFingerprint($Options, $Source, $Stage, [ValidateSet('Test','Production')][string]$ArtifactEnvironment = 'Test') {
	if (-not $Source -or -not [IO.File]::Exists((Join-Path $Stage 'WarrenqF1.Desktop.exe'))) { return }
	$commit = & git -C $Source rev-parse HEAD
	if ($LASTEXITCODE -ne 0) { return }
	# 差分工具单独构建，运行于客户端编译完成后。修改其源码不影响已暂存的客户端。
	$dirty = & git -C $Source status --porcelain -- ':/' ':(exclude,top,glob)External/GeneralUpdate.Tools.Cmd/*.cs'
	if ($LASTEXITCODE -ne 0 -or $dirty) { return }
	. (Join-Path (Split-Path $PSScriptRoot) 'publish-openclaw.ps1')
	$cache = Get-OpenClawArtifactDirectory (Split-Path $Stage) $ArtifactEnvironment
	$repository = Get-OpenClawArtifactSource $cache $ArtifactEnvironment
	$parts = @($Options, $ArtifactEnvironment, $commit, (Get-OpenClawTreeHash $Stage))
	foreach ($path in (Join-Path $cache ([IO.Path]::GetFileName($repository.OpenClawUrl))), (Join-Path $cache 'node_modules.7z'),
		(Join-Path $PSScriptRoot 'publish-win-x64.ps1'), (Join-Path (Split-Path $PSScriptRoot) 'publish-openclaw.ps1')) {
		$parts += (Get-FileHash -LiteralPath $path).Hash
	}
	return ($parts -join '|')
}

function Save-WindowsRetry($Path, $Options, $Source, $Stage, [ValidateSet('Test','Production')][string]$ArtifactEnvironment = 'Test') {
	$fingerprint = Get-WindowsRetryFingerprint $Options $Source $Stage $ArtifactEnvironment
	if ($fingerprint) {
		@{ Fingerprint=$fingerprint } | ConvertTo-Json | Set-Content -LiteralPath $Path -Encoding utf8
		Write-Host '已记录编译结果，重试时将校验后复用。'
	}
}

function Test-WindowsRetry($Path, $Options, $Source, $Stage, [ValidateSet('Test','Production')][string]$ArtifactEnvironment = 'Test') {
	try {
		$saved = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
		$actual = Get-WindowsRetryFingerprint $Options $Source $Stage $ArtifactEnvironment
		return $actual -and $saved.Fingerprint -ceq $actual
	} catch { Write-Warning "上次结果无法校验，将重新编译：$_"; return $false }
}

function Resolve-WindowsNsis {
	if ($env:NSIS_MAKENSIS) {
		if (-not [IO.File]::Exists($env:NSIS_MAKENSIS)) { throw "NSIS_MAKENSIS 指定的文件不存在：$env:NSIS_MAKENSIS" }
		return $env:NSIS_MAKENSIS
	}
	foreach ($path in 'D:\soft\NSIS3.12\NSIS\makensis.exe', "$env:ProgramFiles\NSIS\makensis.exe", "$([Environment]::GetFolderPath('ProgramFilesX86'))\NSIS\makensis.exe") {
		if ([IO.File]::Exists($path)) { return $path }
	}
	$tool = Get-Command makensis.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
	if ($tool) { return $tool.Source }
	throw '未找到 NSIS，请将 makensis.exe 加入 PATH 或设置 NSIS_MAKENSIS。'
}

function Assert-WindowsRelease {
	param($Root, $Current, $Next, $Kind, [bool]$Backup, [switch]$Beta)
	foreach ($value in $Current, $Next) {
		if ($value -notmatch '^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$') { throw "版本号无效：$value" }
	}
	if ([version]$Next -lt [version]$Current) { throw '目标版本不能低于当前版本。' }
	if (Test-Path -LiteralPath (Join-Path $Root '.release-pending')) {
		throw "上次提交被中断，请检查 .release-pending 中记录的备份并恢复后再打包：$Root"
	}
	if ($Backup -and (Test-Path -LiteralPath (Join-Path $Root "back_$Next"))) { throw "已存在 back_$Next，未覆盖。请检查发布版本。" }
	if ($Kind -ne 'upgrade') {
		# 组合任务的安装工具在升级包发布后检查，避免 NSIS 缺失阻塞升级。
		if ($Kind -eq 'installer') { [void](Resolve-WindowsNsis) }
		$file = if ($Beta) { "$Next-beta.exe" } else { "$Next.exe" }
		if (Test-Path -LiteralPath (Join-Path $Root "output/setup/$file")) { throw "安装包 $file 已存在，未覆盖。" }
	}
	if ($Kind -eq 'installer') { return }
	$old = Join-Path $Root 'OldRelease'
	if (-not (Test-Path -LiteralPath $old) -or -not (Get-ChildItem -LiteralPath $old -Force | Select-Object -First 1)) {
		$history = Join-Path $Root 'OutputPatchPackage'
		if ([IO.File]::Exists((Join-Path $history 'oss_config.json')) -or
			([IO.Directory]::Exists($history) -and (Get-ChildItem -LiteralPath $history -File -Filter '*.zip' | Select-Object -First 1))) {
			throw "检测到历史升级包但 OldRelease 缺失或为空。请从已发布的 back_$Current 恢复基线后再打包。"
		}
		return
	}
	$item = Get-Item -LiteralPath $old -Force
	if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "升级基线不是普通目录：$old" }
	$manifest = Join-Path $old 'generalupdate.manifest.json'
	if (-not [IO.File]::Exists($manifest)) { throw "旧版本缺少清单，无法确认升级基线：$manifest" }
	Assert-DesktopReleaseChannel $old -Beta:$Beta
	$actual = ([IO.File]::ReadAllText($manifest) | ConvertFrom-Json).clientVersion
	if ($actual -ne $Current) { throw "升级基线版本为 $actual，与填写的当前版本 $Current 不一致。请核对 OldRelease。" }
	if ($Next -eq $Current) { throw '已有升级基线，生成升级包时目标版本必须高于当前版本。' }
	if (-not [IO.File]::Exists((Join-Path $PSScriptRoot 'GeneralUpdate.Tools.Cmd.exe'))) { throw '未找到 Windows 差分工具。' }
	if (Test-Path -LiteralPath (Join-Path $Root "OutputPatchPackage/patch_v$($Current)_to_v$Next.zip")) { throw '同版本差分包已存在，未覆盖。' }
}

function New-WindowsInstaller {
	param($Staging, $Version, $Destination, [switch]$Beta)
	$template = if ($Beta) { 'Beta.nsi' } else { 'CEIS.nsi' }
	$nsis = Resolve-WindowsNsis
	$arguments = @('/V2', "/DRUNDIR=$([IO.Path]::GetDirectoryName($Destination))", '/DISREMOVEUSERS=0',
		"/DSCRIPTDIR=$PSScriptRoot", "/DPRODUCT_VERSION=$Version", "/DPRODUCT_MAINVERSION=$Version",
		"/DReleaseFile=$Staging", "/DOutPutFile=$Destination", (Join-Path $PSScriptRoot $template))
	& $nsis @arguments
	if ($LASTEXITCODE -ne 0) { throw "Windows 安装包打包失败，退出代码：$LASTEXITCODE" }
}

# 所有新文件都在输出盘准备，提交时只重命名。升级清单最后替换。
function Complete-WindowsRelease {
	param($Root, $Current, $Next, $Kind, [bool]$Backup, $HostUrl, [ref]$GeneratedDelta, [string]$InstallerSource, [switch]$Beta)
	Assert-WindowsRelease $Root $Current $Next $Kind $Backup -Beta:$Beta
	$stage = if ($Kind -eq 'installer' -and $InstallerSource) { $InstallerSource } else { Join-Path $Root 'StagingRelease' }
	Assert-DesktopReleaseChannel $stage -Beta:$Beta
	if ($Beta) { Assert-BetaSettings $stage }
	$old = Join-Path $Root 'OldRelease'
	$patches = Join-Path $Root 'OutputPatchPackage'
	$work = Join-Path $Root ('.release-' + [guid]::NewGuid().ToString('N'))
	$pending = Join-Path $Root '.release-pending'
	$hasOld = [IO.Directory]::Exists($old) -and (Get-ChildItem -LiteralPath $old -Force | Select-Object -First 1)
	$upgrade = $Kind -ne 'installer' -and [version]$Next -gt [version]$Current
	$delta = $upgrade -and $hasOld
	$files = [ordered]@{}
	[void][IO.Directory]::CreateDirectory($work)
	$keep = $false
	try {
		if ($delta) {
			Write-Host '[阶段] 生成差分包'
			$package = "patch_v$($Current)_to_v$Next.zip"
			$feed = Join-Path $patches 'oss_config.json'
			$newFeed = Join-Path $work 'oss_config.json'
			if ([IO.File]::Exists($feed)) { [IO.File]::Copy($feed, $newFeed) }
			Invoke-DesktopDeltaPackage -Tool (Join-Path $PSScriptRoot 'GeneralUpdate.Tools.Cmd.exe') -OldDirectory $old -StagingDirectory $stage -OutputDirectory $work -OssHost $HostUrl -CurrentVersion $Current -NextVersion $Next
			$zip = Join-Path $work $package
			$entry = @(([IO.File]::ReadAllText($newFeed) | ConvertFrom-Json) | Where-Object { $_.Version -eq $Next -and $_.PacketName -eq [IO.Path]::GetFileNameWithoutExtension($package) })
			if ($entry.Count -ne 1 -or -not [IO.File]::Exists($zip) -or [IO.FileInfo]::new($zip).Length -eq 0 -or
				$entry[0].Hash -ne (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash) { throw '升级包与清单不匹配，未提交。' }
			$files[$zip] = Join-Path $patches $package
		} elseif ($upgrade) {
			Write-Host '[阶段] 生成完整升级包'
			$feed = Join-Path $patches 'oss_config.json'
			$newFeed = Join-Path $work 'oss_config.json'
			New-DesktopFullPackage $stage $work $HostUrl $Next -Beta:$Beta -Windows
			$files[(Join-Path $work "full_v$Next.zip")] = Join-Path $patches "full_v$Next.zip"
		}
		# 首次建立基线时没有升级文件，仍在本次事务内直接制作安装包。
		if ($Kind -ne 'upgrade' -and -not $upgrade) {
			Write-Host '[阶段] 生成安装包'
			$file = if ($Beta) { "$Next-beta.exe" } else { "$Next.exe" }
			$installer = Join-Path $work $file
			New-WindowsInstaller $stage $Next $installer -Beta:$Beta
			if (-not [IO.File]::Exists($installer) -or [IO.FileInfo]::new($installer).Length -eq 0) { throw '安装程序缺失或为空。' }
			$files[$installer] = Join-Path $Root "output/setup/$file"
		}
		if (-not $InstallerSource) { Write-Host '[阶段] 校验并备份' }
		if ($Backup) {
			$copy = Join-Path $work "back_$Next"
			Copy-Item -LiteralPath $stage -Destination $copy -Recurse -Force -ErrorAction Stop
			$files[$copy] = Join-Path $Root "back_$Next"
		}
		if ($Kind -ne 'installer') {
			$copy = Join-Path $work 'OldRelease'
			Copy-Item -LiteralPath $stage -Destination $copy -Recurse -Force -ErrorAction Stop
			$files[$copy] = $old
		}
		if ($upgrade) { $files[$newFeed] = $feed }

		$previous = Join-Path $work 'previous'
		[void][IO.Directory]::CreateDirectory($previous)
		$changes = [Collections.Generic.Stack[object]]::new()
		$marker = [IO.File]::Open($pending, 'CreateNew', 'Write', 'None')
		try {
			$bytes = [Text.Encoding]::UTF8.GetBytes(($files | ConvertTo-Json))
			$marker.Write($bytes, 0, $bytes.Length)
			$marker.Flush($true)
			foreach ($source in $files.Keys) {
				$target = $files[$source]
				[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
				$backupPath = Join-Path $previous ([IO.Path]::GetFileName($target))
				$change = @{ Target = $target; Source = $source; Original = $backupPath; Saved = $false; Installed = $false }
				$changes.Push($change)
				if ($target -eq $old -and [IO.Directory]::Exists($old)) {
					[IO.Directory]::Move($old, $backupPath)
					$change.Saved = $true
				}
				if ($delta -and $target -eq $feed -and [IO.File]::Exists($feed)) {
					[IO.File]::Replace($source, $target, $backupPath)
					$change.Saved = $true
				} elseif ([IO.Directory]::Exists($source)) {
					[IO.Directory]::Move($source, $target)
				} else {
					[IO.File]::Move($source, $target)
				}
				$change.Installed = $true
			}
		} catch {
			$failure = $_
			try {
				foreach ($change in $changes) {
					if ($change.Installed) { Move-Item -LiteralPath $change.Target -Destination $change.Source -ErrorAction Stop }
					if ($change.Saved) { Move-Item -LiteralPath $change.Original -Destination $change.Target -ErrorAction Stop }
				}
			} catch {
				$keep = $true
				throw "提交失败：$failure。回滚未完成，保留恢复目录：$work。$_"
			}
			throw $failure
		} finally {
			$marker.Dispose()
			if (-not $keep) { [IO.File]::Delete($pending) }
		}
		if ($null -ne $GeneratedDelta) { $GeneratedDelta.Value = [bool]$upgrade }
		if ($Kind -ne 'installer' -and -not $upgrade) { Write-Host '[结果] 首次建立升级基线，未生成差分包' }
		else { Write-Host '[结果] 产物已校验并提交' }
	} finally {
		if (-not $keep -and -not [IO.File]::Exists($pending)) {
			Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Continue
		}
	}
}
