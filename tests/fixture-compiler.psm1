#requires -Version 7.6
#requires -PSEdition Core

function New-FixtureExecutable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$OutputPath,
        [string]$CompilerPath = (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe')
    )
    $ErrorActionPreference = 'Stop'
    if (-not (Test-Path -LiteralPath $CompilerPath -PathType Leaf)) {
        throw "Fixture compiler unavailable: $CompilerPath. Install the Windows .NET Framework developer tools."
    }
    $output = [IO.Path]::GetFullPath($OutputPath)
    $temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/') + '\'
    if (-not $output.StartsWith($temp, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Fixture executables must be created inside a disposable temporary directory.'
    }
    if (Test-Path -LiteralPath $output) { throw "Fixture output already exists: $output" }
    $sourcePath = Join-Path (Split-Path $output) ([guid]::NewGuid().ToString('N') + '.cs')
    try {
        [IO.File]::WriteAllText($sourcePath, $Source, [Text.UTF8Encoding]::new($false))
        $diagnostics = & $CompilerPath /nologo /target:exe "/out:$output" $sourcePath 2>&1
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $output -PathType Leaf)) {
            if (Test-Path -LiteralPath $output) { Remove-Item -LiteralPath $output -Force }
            throw "Fixture compilation failed: $($diagnostics -join [Environment]::NewLine)"
        }
    }
    finally { Remove-Item -LiteralPath $sourcePath -Force -ErrorAction SilentlyContinue }
}

Export-ModuleMember -Function New-FixtureExecutable
