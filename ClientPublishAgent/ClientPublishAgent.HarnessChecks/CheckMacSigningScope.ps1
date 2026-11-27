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
Write-Host 'macOS signing scope checks passed.'
