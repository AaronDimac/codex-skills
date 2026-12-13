#requires -Version 7.6
#requires -PSEdition Core
param([Parameter(Mandatory)][string]$Lab, [Parameter(Mandatory)][string]$Editor)
$ErrorActionPreference = 'Stop'
$Lab = (Resolve-Path -LiteralPath $Lab).Path
$project = Join-Path $Lab Game
if (Test-Path $project) { throw 'Use an empty lab directory' }
$skill = Join-Path $PSScriptRoot '../../plugins/unity-scene-context/skills/unity-scene-context'
New-Item -ItemType Directory "$project/Assets/Editor","$project/Packages","$project/ProjectSettings" | Out-Null
Copy-Item "$PSScriptRoot/Panel.cs" "$project/Assets"
Copy-Item "$PSScriptRoot/BuildLab.cs" "$project/Assets/Editor"
Copy-Item "$skill/assets/unity/Editor/AgentContext" "$project/Assets/Editor" -Recurse
$contract = Get-Content -Raw "$skill/references/unity-cli-dependency.json" | ConvertFrom-Json
@{dependencies=@{'com.unity.pipeline'=$contract.pipelineInstallation.recommendedVersion;'com.unity.modules.physics'='1.0.0'}} |
    ConvertTo-Json | Set-Content "$project/Packages/manifest.json"
'm_EditorVersion: 6000.0.67f1' | Set-Content "$project/ProjectSettings/ProjectVersion.txt"
$build = Start-Process $Editor -WindowStyle Hidden -Wait -PassThru -ArgumentList "-batchmode -nographics -projectPath `"$project`" -executeMethod BuildLab.Create -quit -logFile `"$Lab/build.log`""
if ($build.ExitCode) { throw "Fixture build failed. See $Lab/build.log" }
Move-Item -LiteralPath "$project/Assets/Editor/BuildLab.cs" -Destination $Lab
Move-Item -LiteralPath "$project/Assets/Editor/BuildLab.cs.meta" -Destination $Lab
Copy-Item "$PSScriptRoot/OpenLab.cs" "$project/Assets/Editor"
Push-Location $project
try {
    "Library/`nTemp/`nLogs/`nUserSettings/`nobj/`nAssets/Editor/" | Set-Content .gitignore
    git init -q
    $original = [IO.File]::ReadAllText("$project/Assets/Base.unity")
    foreach ($limit in 10, 19, 27) {
        [IO.File]::WriteAllText("$project/Assets/Base.unity", $original.Replace('limit: 27', "limit: $limit"))
        if ($limit -ne 27) {
            git add .gitignore Assets Packages ProjectSettings
            git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm "Revision $limit"
            if ($LASTEXITCODE) { throw 'Synthetic history creation failed' }
        }
    }
    (Start-Process $Editor -WindowStyle Hidden -ArgumentList "-projectPath `"$project`" -executeMethod OpenLab.Inspect -logFile `"$Lab/live.log`"" -PassThru).Id
} finally { Pop-Location }
