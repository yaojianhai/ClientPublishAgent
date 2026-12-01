$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'ClientPublishAgent/Scripts/Desktop/mac-package/mac-dmg-notary-resume.ps1')

$root = Join-Path ([IO.Path]::GetTempPath()) ('mac-notary-resume-' + [guid]::NewGuid().ToString('N'))
$stage = Join-Path $root 'stage'
$output = Join-Path $root 'output'
$dmgName = 'WarrenqF1-1.0.0-osx-arm64.dmg'
$script:uploadNames = [Collections.Generic.List[string]]::new()
$script:expectedId = 'd70919d9-063a-4644-a050-09ca95eeac42'
$script:crashOnSubmit = $true
$script:historyName = ''
$script:failWait = $false
$script:failStapler = $false
$script:waitCount = 0

function Invoke-NativeCommand {
	param($Name, [string[]]$Arguments)
	if ($Name -eq 'ln') {
		New-Item -ItemType HardLink -Path $Arguments[1] -Target $Arguments[0] | Out-Null
	}
	elseif ($Name -eq 'codesign') {
		if ($Arguments -notcontains '--verify' -or $Arguments -notcontains '-R') { throw 'Expected signature verification.' }
	}
	elseif ($Name -ne 'xcrun' -or $Arguments[0] -ne 'stapler' -or $Arguments[1] -ne 'validate') {
		throw "Unexpected command: $Name $Arguments"
	}
}
function xcrun {
	if ($args[0] -ne 'notarytool' -or $args[1] -ne 'history' -or $args[3] -ne 'test-profile') { throw 'Unexpected history request.' }
	$global:LASTEXITCODE = 0
	$items = @(@{ name = 'unrelated.dmg'; id = '98d95688-e674-4499-a99e-b99bc14e3239' })
	if ($script:historyName) { $items += @{ name = $script:historyName; id = $script:expectedId } }
	@{ history = $items } | ConvertTo-Json -Compress
}
function Start-MacNotarySubmission {
	param($Path, $Description, $Profile)
	if ($Profile -ne 'test-profile' -or (Get-Content -LiteralPath $Path -Raw) -cne 'signed DMG') { throw 'Wrong submission payload.' }
	$script:uploadNames.Add([IO.Path]::GetFileName($Path))
	if ($script:crashOnSubmit) { throw 'Simulated notarytool exit 138' }
	return $script:expectedId
}
function Wait-MacNotarySubmission {
	param($Id, $Description, $Profile)
	if ($Id -ne $script:expectedId -or $Profile -ne 'test-profile') { throw 'Wrong submission resumed.' }
	$script:waitCount++
	if ($script:failWait) { throw 'Simulated wait error' }
}
function Invoke-StapleWithRetry {
	param($Path)
	[IO.File]::AppendAllText($Path, ' and stapled')
	if ($script:failStapler) { throw 'Simulated stapling failure' }
}
function New-TestCheckpoint {
	$dmgPath = Join-Path $stage $dmgName
	[IO.File]::WriteAllText($dmgPath, 'signed DMG')
	New-MacDmgNotaryCheckpoint -DmgPath $dmgPath -RootDirectory $root -Profile 'test-profile'
}
function Expect-ResumeFailure {
	param($CheckpointPath, $Message, [switch]$RetrySubmission)
	try {
		Complete-MacDmgNotarization -CheckpointPath $CheckpointPath -OutputDirectory $output -RetrySubmission:$RetrySubmission
		throw 'Expected continuation to fail.'
	}
	catch { if (-not $_.Exception.Message.Contains($Message)) { throw } }
}

New-Item -ItemType Directory -Path $stage, $output -Force | Out-Null
try {
	$checkpoint = New-TestCheckpoint
	$finalPath = Join-Path $output $dmgName
	[IO.File]::WriteAllText($finalPath, 'previous release')
	Expect-ResumeFailure -CheckpointPath $checkpoint -Message 'exit 138'
	Expect-ResumeFailure -CheckpointPath $checkpoint -Message '暂未找到提交'
	if ($script:uploadNames.Count -ne 1 -or (Get-Content -LiteralPath $finalPath -Raw) -cne 'previous release') {
		throw 'Ambiguous upload must leave the previous release and avoid resubmission.'
	}

	$script:historyName = $script:uploadNames[0]
	$script:failWait = $true
	Expect-ResumeFailure -CheckpointPath $checkpoint -Message 'wait error'
	$state = Get-Content -LiteralPath $checkpoint -Raw | ConvertFrom-Json
	if ($state.SubmissionId -ne $script:expectedId) { throw 'Recovered submission ID was not saved.' }

	$script:failWait = $false
	$script:failStapler = $true
	$script:historyName = ''
	Expect-ResumeFailure -CheckpointPath $checkpoint -Message 'stapling failure'
	$payload = Join-Path (Split-Path -Parent $checkpoint) 'payload.dmg'
	if ((Get-Content -LiteralPath $payload -Raw) -cne 'signed DMG' -or $script:waitCount -ne 2) {
		throw 'Failed stapling must leave the original payload intact.'
	}
	$script:failStapler = $false
	Complete-MacDmgNotarization -CheckpointPath $checkpoint -OutputDirectory $output
	if ($script:uploadNames.Count -ne 1 -or $script:waitCount -ne 2 -or (Test-Path -LiteralPath $checkpoint) -or
		(Get-Content -LiteralPath $finalPath -Raw) -cne 'signed DMG and stapled') { throw 'Accepted checkpoint was not completed correctly.' }

	$checkpoint = New-TestCheckpoint
	Expect-ResumeFailure -CheckpointPath $checkpoint -Message 'exit 138'
	$script:crashOnSubmit = $false
	Complete-MacDmgNotarization -CheckpointPath $checkpoint -OutputDirectory $output -RetrySubmission
	if ($script:uploadNames.Count -ne 3 -or $script:uploadNames[1] -ceq $script:uploadNames[2]) {
		throw 'Explicit retry must use a fresh upload name for the original payload.'
	}

	$checkpoint = New-TestCheckpoint
	[IO.File]::AppendAllText((Join-Path (Split-Path -Parent $checkpoint) 'payload.dmg'), 'modified')
	Expect-ResumeFailure -CheckpointPath $checkpoint -Message 'DMG 内容已变化' -RetrySubmission
	if ($script:uploadNames.Count -ne 3) { throw 'Modified payload must not be uploaded.' }
	Write-Host 'macOS DMG notarization recovery checks passed.'
}
finally {
	if ((Test-Path -LiteralPath $root) -and (Resolve-Path -LiteralPath $root).Path -eq $root) {
		Remove-Item -LiteralPath $root -Recurse -Force
	}
}
