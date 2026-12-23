$ErrorActionPreference = 'Stop'
$path = Join-Path (Split-Path -Parent $PSScriptRoot) 'ClientPublishAgent\Scripts\Desktop\mac-package\package-mac.ps1'
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count -ne 0) { throw 'macOS packaging script failed to parse.' }
foreach ($name in 'Start-MacNotarySubmission', 'Wait-MacNotarySubmission', 'Submit-ForNotarization') {
    $function = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name }, $true)
    if ($null -eq $function) { throw "Notarization function not found: $name" }
    . ([scriptblock]::Create($function.Extent.Text))
}

$NotaryKeychainProfile = 'test-profile'
$env:APPLE_NOTARY_S3_ACCELERATION = ''
$script:calls = 0
function xcrun {
	$script:calls++
	$global:LASTEXITCODE = $script:fakeExitCode
	Write-Output $script:fakeOutput
}
function Expect-NotaryFailure {
	param([string]$Expected)
	$message = $null
	try { Submit-ForNotarization -Path 'test.dmg' -Description 'macOS DMG' }
	catch { $message = $_.Exception.Message }
	if ($null -eq $message -or -not $message.Contains($Expected)) { throw "Expected failure containing: $Expected; got: $message" }
	return $message
}

$script:fakeExitCode = 1
$script:fakeOutput = 'Error: HTTPClientError.connectTimeout'
$message = Expect-NotaryFailure 'Apple 公证连接超时'
if (-not $message.Contains('提交状态不确定') -or $script:calls -ne 1) { throw 'Ambiguous submission must not be repeated.' }
$script:fakeOutput = 'Error: another failure'
Expect-NotaryFailure 'Apple 公证提交失败' | Out-Null
$script:fakeExitCode = 138
$script:fakeOutput = ''
$beforeCrash = $script:calls
Expect-NotaryFailure '可能异常退出（SIGBUS）' | Out-Null
if ($script:calls -ne ($beforeCrash + 1)) { throw 'A crashing upload must not be submitted again automatically.' }
$script:fakeExitCode = 0
$script:fakeOutput = 'invalid json'
Expect-NotaryFailure '无法解析 Apple 公证结果' | Out-Null
$script:calls = 0
function Start-Sleep { param($Seconds) }
function xcrun {
    $script:calls++
    if ($args[1] -eq 'submit') {
        if ($args -notcontains '--no-s3-acceleration' -or $args -contains '--wait') { throw 'Unexpected submit options.' }
        $global:LASTEXITCODE = 0
        return '{"id":"12345678-1234-1234-1234-123456789abc"}'
    }
    if ($args[1] -ne 'wait' -or $args[2] -ne '12345678-1234-1234-1234-123456789abc') { throw 'Wrong wait request.' }
    if ($script:calls -eq 2) { $global:LASTEXITCODE = 1; return 'Error: HTTPClientError.connectTimeout' }
    $global:LASTEXITCODE = 0
    return '{"status":"Accepted"}'
}
Submit-ForNotarization -Path 'test.dmg' -Description 'macOS DMG'
if ($script:calls -ne 3) { throw 'Expected one submit and two waits.' }
$script:calls = 0
function xcrun {
    $script:calls++
    if ($args[1] -eq 'submit') { $global:LASTEXITCODE = 0; return '{"id":"12345678-1234-1234-1234-123456789abc"}' }
    $global:LASTEXITCODE = 1
    return 'Error: HTTPClientError.readTimeout'
}
$message = Expect-NotaryFailure 'Apple 公证等待失败'
if ($script:calls -ne 6 -or -not $message.Contains('12345678-1234-1234-1234-123456789abc')) { throw 'Wait retries must retain the submission ID.' }
function xcrun {
    if ($args[1] -eq 'submit') { $global:LASTEXITCODE = 0; return '{"id":"12345678-1234-1234-1234-123456789abc"}' }
    $global:LASTEXITCODE = 0
    if ($args[1] -eq 'log') {
        $script:logId = $args[2]
        return '{"issues":[{"severity":"error","path":"WarrenQ.Office.Host","architecture":"arm64","message":"Missing timestamp"}]}'
    }
    return '{"status":"Invalid"}'
}
Expect-NotaryFailure 'Apple 未接受' | Out-Null
if ($script:logId -ne '12345678-1234-1234-1234-123456789abc') { throw 'Missing rejection log.' }
function xcrun {
    if ($args[1] -eq 'submit') {
        if ($args -contains '--no-s3-acceleration') { throw 'Accelerated submission must omit the non-acceleration flag.' }
        $global:LASTEXITCODE = 0
        return '{"id":"12345678-1234-1234-1234-123456789abc"}'
    }
    $global:LASTEXITCODE = 0
    return '{"status":"Accepted","id":"aaaaaaaa-1234-1234-1234-123456789abc"}'
}
$env:APPLE_NOTARY_S3_ACCELERATION = '1'
Expect-NotaryFailure '提交 ID 不匹配' | Out-Null
Remove-Item Env:APPLE_NOTARY_S3_ACCELERATION
$staple = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-StapleWithRetry' }, $true)
. ([scriptblock]::Create($staple.Extent.Text))
$script:calls = 0
function xcrun {
    $script:calls++
    if ($args[0] -ne 'stapler' -or $args[1] -ne 'staple') { throw 'Unexpected stapler command.' }
    if ($script:calls -lt 3) { $global:LASTEXITCODE = 1; return 'temporary failure' }
    $global:LASTEXITCODE = 0
}
Invoke-StapleWithRetry -Path 'test.dmg'
if ($script:calls -ne 3) { throw 'Expected stapler retries.' }
$script:calls = 0
function xcrun { $script:calls++; $global:LASTEXITCODE = 1; return 'failure' }
try { Invoke-StapleWithRetry -Path 'test.dmg'; throw 'Staple failure was ignored.' }
catch { if (-not $_.Exception.Message.Contains('票据装订失败')) { throw } }
if ($script:calls -ne 5) { throw 'Expected bounded stapler retries.' }
Write-Host 'macOS notarization result checks passed.'
