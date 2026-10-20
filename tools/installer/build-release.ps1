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
$paths=@('.agents/plugins/marketplace.json','tests/toolchain.json','LICENSE','README.md')
$paths+=@(Get-ChildItem -LiteralPath (Join-Path $root 'scripts') -File|ForEach-Object {[IO.Path]::GetRelativePath($root,$_.FullName)})
foreach($plugin in $marketplace.plugins){
    if($plugin.name -notmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$'){throw 'Invalid plugin name.'}
    $paths+=@(Get-ChildItem -LiteralPath (Join-Path $root "plugins/$($plugin.name)") -File -Recurse -Force|ForEach-Object {[IO.Path]::GetRelativePath($root,$_.FullName)})
}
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
$plugins=@($marketplace.plugins|ForEach-Object {
    $pluginRoot=Join-Path $root "plugins/$($_.name)"
    $manifest=Get-Content -Raw -LiteralPath (Join-Path $pluginRoot '.codex-plugin/plugin.json')|ConvertFrom-Json
    $descriptor=$null;if(Test-Path -LiteralPath (Join-Path $pluginRoot 'installation.json')){$descriptor=Get-Content -Raw -LiteralPath (Join-Path $pluginRoot 'installation.json')|ConvertFrom-Json}
    [ordered]@{name=$manifest.name;version=$manifest.version;displayName=$manifest.interface.displayName;description=$manifest.description;skills=@(Get-ChildItem -LiteralPath (Join-Path $pluginRoot $manifest.skills) -Directory|ForEach-Object Name);installation=$descriptor}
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
