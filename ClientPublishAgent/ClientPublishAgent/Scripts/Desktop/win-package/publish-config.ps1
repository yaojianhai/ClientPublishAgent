# 无窗口的 PowerShell 可能默认使用系统 OEM 代码页。与打包工具的 UTF-8 日志读取端保持一致。
if ([Console]::IsOutputRedirected -and [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
	$OutputEncoding = [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
	$env:DOTNET_CLI_FORCE_UTF8_ENCODING = '1'
}

function Get-WindowsPublishRootDirectory {
	param([ValidateSet('win-x64','win-arm64')][string]$RuntimeIdentifier = 'win-x64')
	$configPath = Join-Path $PSScriptRoot "publish-config.json"
	if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
		throw "未找到 Windows 发布配置文件：$configPath"
	}

	$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json -ErrorAction Stop
	$rootDirectory = [string]$config.RootDirectory
	if ([string]::IsNullOrWhiteSpace($rootDirectory)) {
		throw "Windows 发布配置未设置 RootDirectory：$configPath"
	}
	$isAbsoluteWindowsPath = $rootDirectory -match '^[a-zA-Z]:[\\/]' -or $rootDirectory -match '^\\\\'
	if (-not $isAbsoluteWindowsPath) {
		throw "Windows 发布 RootDirectory 必须是绝对路径：$rootDirectory"
	}

	if ($RuntimeIdentifier -eq 'win-arm64') {
		$base = $rootDirectory.TrimEnd([char[]]@('/', '\'))
		if ((Split-Path -Leaf $base) -eq 'win-x64') { $rootDirectory = Split-Path -Parent $base }
		return Join-Path $rootDirectory 'win-arm64'
	}
	if ($rootDirectory -match '^[a-zA-Z]:[\\/]$' -or $rootDirectory -match '^\\\\[^\\]+\\[^\\]+[\\/]?$') { return $rootDirectory.TrimEnd('/') }
	return $rootDirectory.TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
}

function Invoke-WindowsBatchWithLegacyEncoding {
	param([Parameter(Mandatory)][string]$CommandLine)

	$originalOutputEncoding = [Console]::OutputEncoding
	try {
		[Console]::OutputEncoding = [System.Text.Encoding]::GetEncoding(936)
		$commandOutput = @(& $env:ComSpec /d /c $CommandLine 2>&1)
		$exitCode = $LASTEXITCODE
	} finally {
		[Console]::OutputEncoding = $originalOutputEncoding
	}
	foreach ($line in $commandOutput) { Write-Host $line }
	return $exitCode
}
