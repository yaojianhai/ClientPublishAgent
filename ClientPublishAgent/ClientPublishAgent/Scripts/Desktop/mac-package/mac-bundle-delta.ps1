function New-MacBundleDelta {
	param([string]$Tool, [string]$BaselineDmg, [string]$TargetDmg, [string]$WorkDirectory,
		[string]$Identity, [string]$BundleIdentifier, [string]$CurrentVersion, [string]$NextVersion)
	$PSNativeCommandUseErrorActionPreference = $false

	function Invoke-DeltaCommand {
		param([string]$Name, [string[]]$Arguments)
		& $Name @Arguments | Out-Host
		if ($LASTEXITCODE -ne 0) { throw "$Name 执行失败（退出代码：$LASTEXITCODE）。" }
	}
	function Get-MountedApp {
		param([string]$Mount, [string]$Version)
		$apps = @(Get-ChildItem -LiteralPath $Mount -Directory -Filter '*.app')
		if ($apps.Count -ne 1 -or ($apps[0].Attributes -band [IO.FileAttributes]::ReparsePoint)) {
			throw "差分基准或目标映像中没有唯一的 .app：$Mount"
		}
		$app = $apps[0].FullName
		$manifest = [IO.File]::ReadAllText((Join-Path $app 'Contents/MacOS/generalupdate.manifest.json')) | ConvertFrom-Json
		if ($manifest.clientVersion -cne $Version) { throw "差分映像内的版本与预期不一致：$Version" }
		Invoke-DeltaCommand 'codesign' @('--verify', '--deep', '--strict', $app)
		return $app
	}

	$payload = Join-Path $WorkDirectory 'payload'
	$image = Join-Path $WorkDirectory 'bundle.delta.dmg'
	$patch = Join-Path $payload 'update.delta'
	$rebuilt = Join-Path $WorkDirectory 'Rebuilt.app'
	New-Item -ItemType Directory -Path $payload -Force | Out-Null
	$mountRoot = [IO.Directory]::CreateTempSubdirectory('warrenq-delta-mount-').FullName
	$baselineMount = Join-Path $mountRoot 'baseline'
	$targetMount = Join-Path $mountRoot 'target'
	$attached = [Collections.Generic.List[string]]::new()
	try {
		New-Item -ItemType Directory -Path $baselineMount, $targetMount | Out-Null
		$requirement = "anchor apple generic and identifier `"$BundleIdentifier.dmg`" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
		foreach ($item in @(@{ Image = $BaselineDmg; Mount = $baselineMount }, @{ Image = $TargetDmg; Mount = $targetMount })) {
			Invoke-DeltaCommand 'codesign' @('--verify', '--strict', '-R', "=$requirement", $item.Image)
			Invoke-DeltaCommand 'hdiutil' @('attach', '-readonly', '-nobrowse', '-noautoopen', '-mountpoint', $item.Mount, $item.Image)
			$attached.Add($item.Mount)
		}
		$baseline = Get-MountedApp -Mount $baselineMount -Version $CurrentVersion
		$target = Get-MountedApp -Mount $targetMount -Version $NextVersion
		Invoke-DeltaCommand $Tool @('create', '--version=4', $baseline, $target, $patch)
		Invoke-DeltaCommand $Tool @('apply', $baseline, $rebuilt, $patch)
		Invoke-DeltaCommand 'codesign' @('--verify', '--deep', '--strict', $rebuilt)
		Invoke-DeltaCommand 'xcrun' @('stapler', 'validate', $rebuilt)
		Invoke-DeltaCommand 'hdiutil' @('create', '-srcfolder', $payload, '-volname', 'Warrenq F1 Delta', '-format', 'UDZO', $image)
		Invoke-DeltaCommand 'codesign' @('--timestamp', '--sign', $Identity, '--identifier', "$BundleIdentifier.delta.$CurrentVersion.$NextVersion", $image)
		Invoke-DeltaCommand 'codesign' @('--verify', '--strict', $image)
		return $image
	}
	finally {
		foreach ($mount in $attached) {
			& hdiutil detach $mount | Out-Host
			if ($LASTEXITCODE -ne 0) { Write-Warning "差分映像卸载失败：$mount" }
		}
		foreach ($directory in @($baselineMount, $targetMount, $mountRoot)) {
			try { if ([IO.Directory]::Exists($directory)) { [IO.Directory]::Delete($directory) } }
			catch [IO.IOException] { Write-Warning "差分挂载目录暂未清理：$directory" }
		}
	}
}
