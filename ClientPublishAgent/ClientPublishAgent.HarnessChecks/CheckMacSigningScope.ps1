$ErrorActionPreference = 'Stop'
$path = Join-Path (Split-Path -Parent $PSScriptRoot) 'ClientPublishAgent/Scripts/Desktop/mac-package/package-mac.ps1'
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw 'Failed to parse packaging script.' }
$function = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Sign-OwnMacCode' }, $true)
if (-not $function) { throw 'Signing function not found.' }
$macScripts = Split-Path -Parent $path
. ([scriptblock]::Create($function.Extent.Text.Replace('$PSScriptRoot', '$macScripts')))
$script:commands = @()
function Invoke-NativeCommand {
    param($Name, [string[]]$Arguments)
    $script:commands += ,@($Name, $Arguments)
}
function Get-MacSigningTeamId {
    param($Path, $Architecture)
    if ((Split-Path -Leaf $Path) -ne 'WarrenqF1.Updater' -or $Architecture -notin @('x86_64','arm64')) { throw 'Wrong signature identity source.' }
    'TEAMID0001'
}
function Initialize-MacBundledNativeSignatures {
    param($AppBundle, $MacOsDirectory, $Identity, $TeamIdentifier)
    if ($TeamIdentifier -ne 'TEAMID0001') { throw 'Actual signing team not forwarded.' }
    $script:commands += ,@('prepare native libraries', @())
}
Sign-OwnMacCode -MacOsDirectory '/app/Contents/MacOS' -AppBundle '/app' -Identity 'test identity' -Architecture 'x86_64'
if ($script:commands.Count -ne 6 -or $script:commands[4][0] -ne 'prepare native libraries') {
    throw 'Expected two signed and verified tools, native library preparation, and then the app.'
}
$signs = @($script:commands | Where-Object { $_[1] -contains '--sign' })
if ($signs.Count -ne 3) { throw 'Expected three signing operations.' }
$targets = @($signs | ForEach-Object { $_[1][-1] -replace '\\', '/' })
if ($targets[0] -ne '/app/Contents/MacOS/update/WarrenqF1.Updater' -or
    $targets[1] -ne '/app/Contents/MacOS/WarrenqAIEngine/Launcher/WarrenqAILauncher' -or
    $targets[2] -ne '/app') { throw "Unexpected signing targets: $targets" }
foreach ($command in $signs) {
    if ($command[1] -contains '--deep' -or $command[1] -notcontains 'runtime') { throw 'Unsafe signing options.' }
}
function Set-ExecutablePermission { param($Path) }
$fixture = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
try {
    foreach ($arch in 'arm64', 'x86_64') {
        $relative = if ($arch -eq 'arm64') { 'AddIn/Office/host/osx-arm64' } else { 'Addin/Office/host/osx-x64' }
        $bundle = Join-Path $fixture "$arch.app"
        $target = Join-Path $bundle "Contents/Resources/$relative/WarrenQ.Office.Host"
        New-Item -ItemType File -Path $target -Force | Out-Null
        $script:commands = @()
        Sign-OwnMacCode -MacOsDirectory (Join-Path $bundle 'Contents/MacOS') -AppBundle $bundle -Identity 'test identity' -Architecture $arch
        $argsUsed = $script:commands[4][1]
        if ($argsUsed[-1] -ne $target -or $argsUsed -notcontains '--timestamp' -or $argsUsed -notcontains 'runtime' -or
            $argsUsed -notcontains '--sign' -or $script:commands[5][1] -notcontains '--verify' -or
            $script:commands[-1][1][-1] -ne $bundle) { throw "Office Host signing failed for $arch" }
    }
}
finally { Remove-Item -LiteralPath $fixture -Recurse -Force }
foreach ($functionName in 'Get-MacSigningTeamId', 'Get-MacSupplementalSigningMode', 'Initialize-MacBundledNativeSignatures') {
    $definition = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $functionName }, $true)
    . ([scriptblock]::Create($definition.Extent.Text))
}
$root = Join-Path ([IO.Path]::GetTempPath()) ('mac-signing-scope-' + [guid]::NewGuid().ToString('N'))
$app = Join-Path $root 'Test.app'
$macos = Join-Path $app 'Contents/MacOS'
$engine = Join-Path $macos 'WarrenqAIEngine'
$script:signatures = @{
    '7zz' = @{ x86_64 = 'Unsigned' }
    'node' = @{ x86_64 = 'Vendor' }
    'addon.node' = @{ x86_64 = 'Vendor' }
    'libonigwrap.dylib' = @{ x86_64 = 'Unsigned' }
    'libpdfium.dylib' = @{ x86_64 = 'Unsigned' }
    'libAvaloniaNative.dylib' = @{ x86_64 = 'AdHoc'; arm64 = 'AdHoc' }
    'libSkiaSharp.dylib' = @{ x86_64 = 'Vendor'; arm64 = 'Vendor' }
    'libHarfBuzzSharp.dylib' = @{ x86_64 = 'DeveloperId' }
    'update/runtimes/osx/native/libHarfBuzzSharp.dylib' = @{ x86_64 = 'Vendor' }
    'WarrenqAIEngine/libSkiaSharp.dylib' = @{ x86_64 = 'Vendor' }
}
$script:thirdPartySigns = [Collections.Generic.List[object]]::new()
$script:verifiedNames = [Collections.Generic.List[string]]::new()
function Get-TestSignatureKey([string]$Path) {
    $relativePath = [IO.Path]::GetRelativePath($macos, $Path).Replace('\', '/')
    if ($script:signatures.ContainsKey($relativePath)) { return $relativePath }
    return Split-Path -Leaf $Path
}
function lipo {
    $global:LASTEXITCODE = 0
    $script:signatures[(Get-TestSignatureKey $args[-1])].Keys -join ' '
}
function codesign {
    $global:LASTEXITCODE = 0
    if ($args -contains '--display' -and (Split-Path -Leaf $args[-1]) -eq 'WarrenqF1.Updater') {
        'Authority=Developer ID Application: Example'
        'TeamIdentifier=TEAMID0001'
        return
    }
    $name = Get-TestSignatureKey $args[-1]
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
        $teamRequired = $args[[array]::IndexOf($args, '-R') + 1] -match 'subject\.OU'
        if ($teamRequired -and $args[[array]::IndexOf($args, '-R') + 1] -notmatch 'TEAMID0001') { throw 'Wrong team requirement.' }
        $validSignatures = if ($teamRequired) { @('DeveloperId', 'Apple') } else { @('DeveloperId', 'Vendor', 'Apple') }
        if (@($slices.Values | Where-Object { $_ -notin $validSignatures }).Count -gt 0) {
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
    New-Item -ItemType Directory -Path (Join-Path $engine 'node'), (Join-Path $macos 'update/runtimes/osx/native') -Force | Out-Null
    foreach ($relative in @('libonigwrap.dylib', 'libpdfium.dylib', 'libAvaloniaNative.dylib', 'libSkiaSharp.dylib', 'libHarfBuzzSharp.dylib',
        'update/runtimes/osx/native/libHarfBuzzSharp.dylib', 'WarrenqAIEngine/libSkiaSharp.dylib', 'addon.node', 'library.so', 'WarrenqAIEngine/7zz', 'WarrenqAIEngine/node/node')) {
        Set-Content -LiteralPath (Join-Path $macos $relative) -Value 'fixture'
    }

    $teamIdentifier = Get-MacSigningTeamId -Path (Join-Path $macos 'update/WarrenqF1.Updater') -Architecture 'x86_64'
    if ($teamIdentifier -ne 'TEAMID0001') { throw 'Could not read the Team ID from the signed updater.' }
    $params = @{ AppBundle = $app; MacOsDirectory = $macos; Identity = 'test identity'; TeamIdentifier = $teamIdentifier }
    $script:signatures['libAvaloniaNative.dylib'].arm64 = 'DeveloperId'
    $script:signatures['libpdfium.dylib'].x86_64 = 'DamagedAdHoc'
    $script:signatures['node'].x86_64 = 'Unsigned'
    $script:signatures['libSkiaSharp.dylib'].x86_64 = 'DamagedVendor'
    $message = ''
    try { Initialize-MacBundledNativeSignatures @params }
    catch { $message = $_.Exception.Message }
    if ($message -notmatch '第三方原生组件签名检查失败（4 项）' -or $message -notmatch 'libAvaloniaNative.dylib' -or
        $message -notmatch 'libpdfium.dylib' -or $message -notmatch 'libSkiaSharp.dylib' -or
        $message -notmatch '保留 Node 原签名' -or $script:thirdPartySigns.Count -ne 0) {
        throw "Preflight failed to preserve conflicting or damaged signatures: $message"
    }
    $script:signatures['libAvaloniaNative.dylib'].arm64 = 'AdHoc'
    $script:signatures['libpdfium.dylib'].x86_64 = 'Unsigned'
    $script:signatures['node'].x86_64 = 'Vendor'
    $script:signatures['libSkiaSharp.dylib'].x86_64 = 'Vendor'
    $script:verifiedNames.Clear()
    Initialize-MacBundledNativeSignatures @params

    $signedNames = $script:thirdPartySigns.Name
    $vendorLibraries = @('libSkiaSharp.dylib', 'update/runtimes/osx/native/libHarfBuzzSharp.dylib')
    $expected = @('libonigwrap.dylib', 'libpdfium.dylib', 'libAvaloniaNative.dylib', '7zz') + $vendorLibraries
    if ($signedNames.Count -ne $expected.Count -or @($expected | Where-Object { $_ -notin $signedNames }).Count) {
        throw "Unexpected supplemental signing targets: $signedNames"
    }
    foreach ($sign in $script:thirdPartySigns) {
        if (($sign.Arguments -contains '--force') -ne ($sign.Name -eq 'libAvaloniaNative.dylib' -or $sign.Name -in $vendorLibraries) -or
            ($sign.Arguments -contains 'runtime') -ne ($sign.Name -eq '7zz') -or
            ($sign.Arguments -contains '--preserve-metadata=identifier') -ne ($sign.Name -in $vendorLibraries) -or
            @($script:verifiedNames | Where-Object { $_ -eq $sign.Name }).Count -lt 2) {
            throw "Unexpected signing or verification for $($sign.Name)"
        }
    }
    if ($script:verifiedNames -contains 'library.so' -or $script:verifiedNames -notcontains 'addon.node' -or
        $script:verifiedNames -notcontains 'node' -or $script:verifiedNames -notcontains 'libSkiaSharp.dylib') { throw 'Unexpected verification scope.' }
    Initialize-MacBundledNativeSignatures @params
    if ($script:thirdPartySigns.Count -ne $expected.Count) { throw 'Valid same-team signatures must not be replaced again.' }
}
finally {
    if ((Test-Path -LiteralPath $root) -and (Resolve-Path -LiteralPath $root).Path -eq $root) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
Write-Host 'macOS signing scope checks passed.'
