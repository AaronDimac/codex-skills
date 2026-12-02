#requires -Version 7.6
#requires -PSEdition Core
Import-Module (Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts/agent-platform.psm1') -DisableNameChecking

function New-FixtureExecutable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$OutputPath,
        [string]$CompilerPath = (Get-Command dotnet -CommandType Application -ErrorAction Stop | Select-Object -First 1 -ExpandProperty Source)
    )
    $ErrorActionPreference = 'Stop'
    if (-not (Test-Path -LiteralPath $CompilerPath -PathType Leaf)) {
        throw "Fixture compiler unavailable: $CompilerPath. Install the .NET 10 SDK."
    }
    $output = Assert-AgentPathWithinRoot -Root ([IO.Path]::GetTempPath()) -Path $OutputPath
    if (Test-Path -LiteralPath $output) { throw "Fixture output already exists: $output" }
    $parent = Split-Path $output -Parent
    $buildRoot = Join-Path $parent ('fixture-build-' + [guid]::NewGuid().ToString('N'))
    $assembly = [IO.Path]::GetFileNameWithoutExtension($output)
    $escaped = [Security.SecurityElement]::Escape($assembly)
    New-Item -ItemType Directory -Path $buildRoot -Force | Out-Null
    try {
        [IO.File]::WriteAllText((Join-Path $buildRoot 'Program.cs'), $Source, [Text.UTF8Encoding]::new($false))
        $project = '<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><OutputType>Exe</OutputType><TargetFramework>net10.0</TargetFramework><AssemblyName>' + $escaped + '</AssemblyName><UseAppHost>true</UseAppHost><NuGetAudit>false</NuGetAudit></PropertyGroup></Project>'
        [IO.File]::WriteAllText((Join-Path $buildRoot 'Fixture.csproj'), $project)
        $bin = Join-Path $buildRoot 'output'
        $diagnostics = & $CompilerPath build (Join-Path $buildRoot 'Fixture.csproj') --output $bin --nologo --verbosity quiet 2>&1
        if ($LASTEXITCODE -ne 0) { throw "Fixture compilation failed: $($diagnostics -join [Environment]::NewLine)" }
        $apphost = Join-Path $bin ($assembly + $(if ($IsWindows) { '.exe' } else { '' }))
        if (-not (Test-Path -LiteralPath $apphost -PathType Leaf)) { throw 'Fixture compilation failed: apphost missing.' }
        # Apphosts need their managed assembly/runtime descriptors beside them.
        foreach ($file in Get-ChildItem -LiteralPath $bin -File | Where-Object Extension -in '.dll', '.json') {
            Copy-Item -LiteralPath $file.FullName -Destination $parent -Force
        }
        Copy-Item -LiteralPath $apphost -Destination $output
        if (-not $IsWindows) { & chmod +x $output; if ($LASTEXITCODE) { throw 'Cannot mark fixture executable.' } }
    }
    finally {
        [void](Assert-AgentPathWithinRoot -Root $parent -Path $buildRoot)
        Remove-Item -LiteralPath $buildRoot -Recurse -Force
    }
}

Export-ModuleMember -Function New-FixtureExecutable
