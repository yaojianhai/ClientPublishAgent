$ErrorActionPreference = 'Stop'
$path = Join-Path (Split-Path -Parent $PSScriptRoot) 'ClientPublishAgent/Scripts/Desktop/mac-package/package-mac.ps1'
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw 'Failed to parse packaging script.' }
$function = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Sign-OwnMacCode' }, $true)
if (-not $function) { throw 'Signing function not found.' }
. ([scriptblock]::Create($function.Extent.Text))
$script:commands = @()
function Invoke-NativeCommand {
    param($Name, [string[]]$Arguments)
    $script:commands += ,@($Name, $Arguments)
}
Sign-OwnMacCode -MacOsDirectory '/app/Contents/MacOS' -AppBundle '/app' -Identity 'test identity'
if ($script:commands.Count -ne 5) { throw 'Expected two signed and verified tools followed by the app.' }
$signs = @($script:commands | Where-Object { $_[1] -contains '--sign' })
if ($signs.Count -ne 3) { throw 'Expected three signing operations.' }
$targets = @($signs | ForEach-Object { $_[1][-1] -replace '\\', '/' })
if ($targets[0] -ne '/app/Contents/MacOS/update/WarrenqF1.Updater' -or
    $targets[1] -ne '/app/Contents/MacOS/WarrenqAIEngine/Launcher/WarrenqAILauncher' -or
    $targets[2] -ne '/app') { throw "Unexpected signing targets: $targets" }
foreach ($command in $signs) {
    if ($command[1] -contains '--deep' -or $command[1] -notcontains 'runtime') { throw 'Unsafe signing options.' }
}
foreach ($functionName in 'Get-MacSupplementalSigningMode', 'Initialize-MacBundledNativeSignatures') {
    $definition = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $functionName }, $true)
    . ([scriptblock]::Create($definition.Extent.Text))
}
$root = Join-Path ([IO.Path]::GetTempPath()) ('mac-signing-scope-' + [guid]::NewGuid().ToString('N'))
$app = Join-Path $root 'Test.app'
$macos = Join-Path $app 'Contents/MacOS'
$engine = Join-Path $macos 'WarrenqAIEngine'
$script:signatures = @{
    '7zz' = @{ x86_64 = 'Unsigned' }
    'node' = @{ x86_64 = 'DeveloperId' }
    'addon.node' = @{ x86_64 = 'DeveloperId' }
    'libonigwrap.dylib' = @{ x86_64 = 'Unsigned' }
    'libpdfium.dylib' = @{ x86_64 = 'Unsigned' }
    'libAvaloniaNative.dylib' = @{ x86_64 = 'AdHoc'; arm64 = 'AdHoc' }
    'libSkiaSharp.dylib' = @{ x86_64 = 'DeveloperId'; arm64 = 'DeveloperId' }
}
$script:thirdPartySigns = [Collections.Generic.List[object]]::new()
$script:verifiedNames = [Collections.Generic.List[string]]::new()
function lipo {
    $global:LASTEXITCODE = 0
    $script:signatures[(Split-Path -Leaf $args[-1])].Keys -join ' '
}
function codesign {
    $name = Split-Path -Leaf $args[-1]
    $slices = $script:signatures[$name]
    if ($null -eq $slices) { throw "Unexpected native component: $name" }
    $archFlag = [array]::IndexOf($args, '--architecture')
    $slice = if ($archFlag -ge 0) { $slices[$args[$archFlag + 1]] }
    $global:LASTEXITCODE = 0
    if ($args -contains '--display') {
        switch ($slice) {
            'Unsigned' { $global:LASTEXITCODE = 1; 'code object is not signed at all' }
            { $_ -in 'AdHoc', 'DamagedAdHoc' } { 'Signature=adhoc' }
            default { 'Authority=Developer ID Application: Original Vendor' }
        }
        return
    }
    if ($args -contains '--sign') {
        if ($args -contains '--deep' -or $args -notcontains '--timestamp') { throw 'Unsafe supplemental signing options.' }
        $script:thirdPartySigns.Add([pscustomobject]@{ Name = $name; Arguments = $args })
        foreach ($architecture in @($slices.Keys)) { $slices[$architecture] = 'DeveloperId' }
        return
    }
    if ($args -notcontains '--verify') { throw 'Unexpected codesign command.' }
    if ($args -contains '-R') {
        if ($args -notcontains '--all-architectures') { throw 'Release verification must cover every slice.' }
        $script:verifiedNames.Add($name)
        if (@($slices.Values | Where-Object { $_ -ne 'DeveloperId' }).Count -gt 0) {
            $global:LASTEXITCODE = 1
            'code failed to satisfy specified code requirement(s)'
        }
    }
    elseif ($slice -eq 'DamagedAdHoc') {
        $global:LASTEXITCODE = 1
        'invalid signature'
    }
}
function Invoke-NativeCommand {
    param($Name, [string[]]$Arguments)
    & $Name @Arguments
    if ($LASTEXITCODE -ne 0) { throw "Native verification failed: $Name" }
}
function file {
    $global:LASTEXITCODE = 0
    if ($args[-1].EndsWith('.node')) { 'Mach-O universal binary'; 'second architecture' }
    else { 'ELF shared object' }
}
try {
    New-Item -ItemType Directory -Path (Join-Path $engine 'node') -Force | Out-Null
    foreach ($relative in @('libonigwrap.dylib', 'libpdfium.dylib', 'libAvaloniaNative.dylib', 'libSkiaSharp.dylib', 'addon.node', 'library.so', 'WarrenqAIEngine/7zz', 'WarrenqAIEngine/node/node')) {
        Set-Content -LiteralPath (Join-Path $macos $relative) -Value 'fixture'
    }

    $params = @{ AppBundle = $app; MacOsDirectory = $macos; Identity = 'test identity' }
    $script:signatures['libAvaloniaNative.dylib'].arm64 = 'DeveloperId'
    $script:signatures['libpdfium.dylib'].x86_64 = 'DamagedAdHoc'
    $script:signatures['node'].x86_64 = 'Unsigned'
    $message = ''
    try { Initialize-MacBundledNativeSignatures @params }
    catch { $message = $_.Exception.Message }
    if ($message -notmatch '第三方原生组件签名检查失败（3 项）' -or $message -notmatch 'libAvaloniaNative.dylib' -or
        $message -notmatch 'libpdfium.dylib' -or $message -notmatch '保留 Node 原签名' -or $script:thirdPartySigns.Count -ne 0) {
        throw "Preflight failed to preserve conflicting or damaged signatures: $message"
    }
    $script:signatures['libAvaloniaNative.dylib'].arm64 = 'AdHoc'
    $script:signatures['libpdfium.dylib'].x86_64 = 'Unsigned'
    $script:signatures['node'].x86_64 = 'DeveloperId'
    $script:verifiedNames.Clear()
    Initialize-MacBundledNativeSignatures @params

    $signedNames = $script:thirdPartySigns.Name
    if ($signedNames.Count -ne 4 -or @('libonigwrap.dylib','libpdfium.dylib','libAvaloniaNative.dylib','7zz' | Where-Object { $_ -notin $signedNames }).Count) {
        throw "Unexpected supplemental signing targets: $signedNames"
    }
    foreach ($sign in $script:thirdPartySigns) {
        if (($sign.Arguments -contains '--force') -ne ($sign.Name -eq 'libAvaloniaNative.dylib') -or
            ($sign.Arguments -contains 'runtime') -ne ($sign.Name -eq '7zz') -or
            @($script:verifiedNames | Where-Object { $_ -eq $sign.Name }).Count -ne 2) {
            throw "Unexpected signing or verification for $($sign.Name)"
        }
    }
    if ($script:verifiedNames -contains 'library.so' -or $script:verifiedNames -notcontains 'addon.node' -or
        $script:verifiedNames -notcontains 'node' -or $script:verifiedNames -notcontains 'libSkiaSharp.dylib') { throw 'Unexpected verification scope.' }
}
finally {
    if ((Test-Path -LiteralPath $root) -and (Resolve-Path -LiteralPath $root).Path -eq $root) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
Write-Host 'macOS signing scope checks passed.'
