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
$preflight = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Assert-MacBundledNativeSignatures' }, $true)
. ([scriptblock]::Create($preflight.Extent.Text))
$root = Join-Path ([IO.Path]::GetTempPath()) ('mac-signing-scope-' + [guid]::NewGuid().ToString('N'))
$app = Join-Path $root 'Test.app'
$macos = Join-Path $app 'Contents/MacOS'
$engine = Join-Path $macos 'WarrenqAIEngine'
$script:invalidNames = @('libonigwrap.dylib', 'libpdfium.dylib')
$script:verifiedNames = [Collections.Generic.List[string]]::new()
function codesign {
    if ($args -notcontains '--verify' -or $args -contains '--sign' -or $args -notcontains '--all-architectures' -or $args -notcontains '-R') {
        throw 'Third-party preflight must only verify signatures.'
    }
    $name = Split-Path -Leaf $args[-1]
    $script:verifiedNames.Add($name)
    $global:LASTEXITCODE = 0
    if ($name -in $script:invalidNames) {
        $global:LASTEXITCODE = 1
        "${name}: code object is not signed at all"
    }
}
function file {
    $global:LASTEXITCODE = 0
    if ($args[-1].EndsWith('.node')) { 'Mach-O universal binary'; 'second architecture' }
    else { 'ELF shared object' }
}
try {
    New-Item -ItemType Directory -Path (Join-Path $engine 'node') -Force | Out-Null
    foreach ($relative in @('libonigwrap.dylib', 'libpdfium.dylib', 'libSkiaSharp.dylib', 'addon.node', 'library.so', 'WarrenqAIEngine/7zz', 'WarrenqAIEngine/node/node')) {
        Set-Content -LiteralPath (Join-Path $macos $relative) -Value 'fixture'
    }
    $message = ''
    try { Assert-MacBundledNativeSignatures -AppBundle $app -MacOsDirectory $macos }
    catch { $message = $_.Exception.Message }
    if ($message -notmatch '第三方原生组件签名检查失败（2 项）' -or $message -notmatch 'libonigwrap.dylib' -or $message -notmatch 'libpdfium.dylib') {
        throw "Preflight did not report both invalid libraries: $message"
    }
    if ($script:verifiedNames.Count -ne 6 -or $script:verifiedNames -contains 'library.so' -or $script:verifiedNames -notcontains 'addon.node' -or
        $script:verifiedNames -notcontains 'node' -or $script:verifiedNames -notcontains '7zz') { throw 'Unexpected preflight verification scope.' }
    $script:invalidNames = @()
    Assert-MacBundledNativeSignatures -AppBundle $app -MacOsDirectory $macos
}
finally {
    if ((Test-Path -LiteralPath $root) -and (Resolve-Path -LiteralPath $root).Path -eq $root) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
Write-Host 'macOS signing scope checks passed.'
