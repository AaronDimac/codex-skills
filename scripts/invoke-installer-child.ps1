#requires -Version 7.6
#requires -PSEdition Core
param([Parameter(Mandatory)][string]$RequestPath)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
try {
    $request = Get-Content -Raw -LiteralPath $RequestPath | ConvertFrom-Json -AsHashtable
    if ($request.parameters) {
        $parameters = $request.parameters
        & $request.path @parameters
    } else {
        $arguments = @($request.arguments | ForEach-Object { [string]$_ })
        & $request.path @arguments
        if ($LASTEXITCODE) { exit $LASTEXITCODE }
    }
} catch { Write-Error $_; exit 1 }
