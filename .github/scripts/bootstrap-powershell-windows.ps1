$ErrorActionPreference = 'Stop'
$version = (Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '../../tests/toolchain.json') | ConvertFrom-Json).powershellVersion
$asset = "PowerShell-$version-win-x64.zip"
$base = "https://github.com/PowerShell/PowerShell/releases/download/v$version"
$archive = Join-Path $env:RUNNER_TEMP $asset
Invoke-WebRequest "$base/$asset" -OutFile $archive
$hashPath = Join-Path $env:RUNNER_TEMP 'powershell-hashes.sha256'
Invoke-WebRequest "$base/hashes.sha256" -OutFile $hashPath
$hashes = Get-Content -Raw -LiteralPath $hashPath
$line = @($hashes -split '\r?\n' | Where-Object { $_ -match ('\s+\*?' + [regex]::Escape($asset) + '$') })
if ($line.Count -ne 1) { throw 'Expected one published archive checksum.' }
$expected = ($line[0] -split '\s+')[0]
if ($expected -notmatch '^[a-fA-F0-9]{64}$' -or (Get-FileHash $archive -Algorithm SHA256).Hash -ne $expected) {
    throw 'PowerShell archive checksum mismatch.'
}
$destination = Join-Path $env:RUNNER_TEMP "pwsh-$version"
Expand-Archive -LiteralPath $archive -DestinationPath $destination
"REGRESSION_PWSH=$(Join-Path $destination 'pwsh.exe')" >> $env:GITHUB_ENV
$destination >> $env:GITHUB_PATH
