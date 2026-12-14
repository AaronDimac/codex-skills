#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param([ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version='0.2.0')
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
$output=Join-Path $PSScriptRoot 'artifacts'
New-Item -ItemType Directory -Path $output -Force|Out-Null
& python (Join-Path $root 'tests/validate-plugins.py')
if($LASTEXITCODE){throw 'Plugin validation failed.'}
$bundle=Join-Path $output 'skill-bundle.zip'
$marketplace=Get-Content -Raw -LiteralPath (Join-Path $root '.agents/plugins/marketplace.json')|ConvertFrom-Json
# Ship offline guides and evidence without pulling in private docs or benchmark executables.
$bundlePaths = @(
    '.agents/plugins/marketplace.json', 'tests/toolchain.json', 'LICENSE', ':(glob)scripts/*'
    'README.md', 'SECURITY.md', 'CONTRIBUTING.md', 'docs/installation.md', 'docs/adding-plugins.md'
    ':(glob)docs/benchmarks/**/*.md', ':(glob)docs/benchmarks/evidence/*.csv', 'docs/benchmarks/live-input.svg'
    'tools/installer/README.md', 'tools/scene-bench/project-results.md', 'tools/scene-bench/results.md'
    'tools/scene-bench/release-review.md'
)
foreach($plugin in $marketplace.plugins){
    if($plugin.name -notmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$'){throw 'Invalid plugin name.'}
    $bundlePaths+="plugins/$($plugin.name)"
}
$paths=@(& git -C $root -c core.quotepath=false ls-files -- $bundlePaths)
if($LASTEXITCODE -or -not $paths){throw 'Could not list tracked release inputs.'}
$ignored=@(& git -C $root ls-files --cached --ignored --exclude-per-directory=.gitignore -- $bundlePaths)
if($LASTEXITCODE){throw 'Could not check release inputs against repository ignore rules.'}
if($ignored){throw "Tracked release inputs match repository ignore rules: $($ignored -join ', ')"}
$stream=[IO.File]::Open($bundle,[IO.FileMode]::Create)
try{
    $zip=[IO.Compression.ZipArchive]::new($stream,[IO.Compression.ZipArchiveMode]::Create,$true)
    try{foreach($path in @($paths|Sort-Object -Unique)){
        if($path -match '(^|[\\/])(\.git|bin|obj|Library|node_modules)([\\/]|$)'){throw "Generated or private directory in bundle: $path"}
        $entry=$zip.CreateEntry($path.Replace('\','/'),[IO.Compression.CompressionLevel]::Optimal)
        $sourceStream=[IO.File]::OpenRead((Join-Path $root $path));$target=$entry.Open()
        try{$sourceStream.CopyTo($target)}finally{$sourceStream.Dispose();$target.Dispose()}
    }}finally{$zip.Dispose()}
}finally{$stream.Dispose()}
$plugins=@(foreach($plugin in $marketplace.plugins){
    $pluginRoot=Join-Path $root "plugins/$($plugin.name)"
    $manifest=Get-Content -Raw -LiteralPath (Join-Path $pluginRoot '.codex-plugin/plugin.json')|ConvertFrom-Json
    $descriptor=$null;if("plugins/$($plugin.name)/installation.json" -in $paths){$descriptor=Get-Content -Raw -LiteralPath (Join-Path $pluginRoot 'installation.json')|ConvertFrom-Json}
    $skillsDirectory=$manifest.skills -replace '^\./|/$',''
    $skillsPrefix="plugins/$($plugin.name)/$skillsDirectory/"
    $skills=@(foreach($path in $paths){if($path -cmatch ('^' + [regex]::Escape($skillsPrefix) + '([^/]+)/SKILL\.md$')){$Matches[1]}})
    [ordered]@{name=$manifest.name;version=$manifest.version;displayName=$manifest.interface.displayName;description=$manifest.description;skills=$skills;installation=$descriptor}
})
[ordered]@{schemaVersion=1;installerVersion=$Version;minimumInstallerVersion='0.2.0';bundleSha256=(Get-FileHash -LiteralPath $bundle -Algorithm SHA256).Hash.ToLowerInvariant();plugins=$plugins}|ConvertTo-Json -Depth 20|Set-Content -LiteralPath (Join-Path $output 'catalog.json') -Encoding utf8NoBOM
& dotnet publish (Join-Path $PSScriptRoot 'AgentSkills.Installer/AgentSkills.Installer.csproj') -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:Version=$Version -p:PublishTrimmed=false -o (Join-Path $output 'publish') --nologo
if($LASTEXITCODE){throw 'Desktop publish failed.'}
Copy-Item -LiteralPath (Join-Path $output 'publish/AgentSkillsInstaller.exe') -Destination (Join-Path $output 'AgentSkillsInstaller-win-x64.exe') -Force
@('AgentSkillsInstaller-win-x64.exe','skill-bundle.zip','catalog.json')|ForEach-Object {
    $hash=(Get-FileHash -LiteralPath (Join-Path $output $_) -Algorithm SHA256).Hash.ToLowerInvariant()
    "$hash  $_"
}|Set-Content -LiteralPath (Join-Path $output 'checksums.sha256') -Encoding utf8NoBOM
Write-Host "Release $Version assets are ready in $output. Review them before publishing."
