#requires -Version 7.6
#requires -PSEdition Core
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'agent-platform.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'unity-context-benchmark.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'unity-serialized-context.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'unity-cli-support.psm1') -DisableNameChecking

function New-WorkflowBenchmarkCodexEnvironment($HomePath) {
    # A standalone CLI has no Desktop package identity or access to its tool transport.
    return @{
        CODEX_HOME=$HomePath
        CODEX_WINDOWS_REGISTERED_CORE=$null
        CODEX_WINDOWS_SANDBOX_PACKAGE_FAMILY=$null
        CODEX_APP_RUNTIME_CLI_PATH=$null
        CODEX_APP_TOOLS_PIPE_PATH=$null
    }
}

function Get-WorkflowBenchmarkDependencies($Root, $UnityCliPath) {
    $cliPath=(Resolve-Path -LiteralPath $UnityCliPath).Path
    if ([IO.Path]::GetFileName($cliPath) -ne 'unity.exe') { throw 'Select the Unity CLI executable named unity.exe.' }
    $contract=Get-SceneCliContract
    $cli=New-SceneCliState -Root $Root -UnityCliPath $cliPath
    if (-not $cli.Path -or $cli.Version -cne $contract.requiredVersion) { throw "Workflow benchmark requires Unity CLI $($contract.requiredVersion). Detected: $($cli.Version)." }
    $pipeline=$contract.pipelineInstallation
    $manifest=Get-Content -LiteralPath (Join-Path $Root 'Packages/manifest.json') -Raw | ConvertFrom-Json -AsHashtable
    $lock=Get-Content -LiteralPath (Join-Path $Root 'Packages/packages-lock.json') -Raw | ConvertFrom-Json -AsHashtable
    $locked=$lock.dependencies[$pipeline.packageId]
    if ($manifest.dependencies[$pipeline.packageId] -cne $pipeline.recommendedVersion -or $locked.version -cne $pipeline.recommendedVersion -or $locked.source -cne 'registry' -or $locked.depth -ne 0) {
        throw "Install and resolve registry package $($pipeline.packageId) $($pipeline.recommendedVersion) on the benchmark checkout before running."
    }
    return @{path=$cliPath;version=$cli.Version;sha256=(Get-BenchmarkHash $cliPath);pipelineVersion=$locked.version;contractVersion=$contract.contractVersion}
}

function Assert-WorkflowBenchmarkToolInventory($State, $Condition, [string[]]$AllowedSkillPaths) {
    foreach ($table in @('mcp_servers','plugins')) {
        foreach ($entry in $State.config[$table].Values) {
            if ($entry.enabled -isnot [bool] -or $entry.enabled) { throw "Enabled or unverified ${table} entry in $condition worker." }
        }
    }
    $enabled=@($State.skills | Where-Object enabled)
    if ($Condition -eq 'baseline') {
        if ($enabled.Count) { throw 'Skill isolation failed for baseline.' }
        return
    }
    $allowed=@($AllowedSkillPaths | ForEach-Object { [IO.Path]::GetFullPath($_) })
    if ($enabled.Count -ne 1 -or -not $enabled[0].path -or ([IO.Path]::GetFullPath($enabled[0].path) -notin $allowed)) {
        throw 'Skill isolation failed for skill worker.'
    }
}

function Get-WorkflowBenchmarkRepository($Root) {
    return (New-SerializedContext $Root -RequireGit).Repo
}

function New-WorkflowBenchmarkGitEnvironment($RepositoryRoot, $Config) {
    $settings=$Config.shell_environment_policy.set
    $environment=@{}
    $countText=if ($settings -and $settings.Contains('GIT_CONFIG_COUNT')) { $settings.GIT_CONFIG_COUNT } else { [Environment]::GetEnvironmentVariable('GIT_CONFIG_COUNT') }
    if (-not $countText) { $countText='0' }
    $count=0
    if (-not [int]::TryParse($countText,[ref]$count) -or $count -lt 0 -or $count -gt 1000) { throw 'Invalid inherited GIT_CONFIG_COUNT.' }
    # Append trust without replacing the caller's process-scoped Git configuration.
    for ($i=0;$i -lt $count;$i++) {
        foreach ($key in @("GIT_CONFIG_KEY_$i","GIT_CONFIG_VALUE_$i")) {
            $value=if ($settings -and $settings.Contains($key)) { $settings[$key] } else { [Environment]::GetEnvironmentVariable($key) }
            if ($null -eq $value) { throw "Missing inherited $key." }
            $environment[$key]=[string]$value
        }
    }
    $environment.GIT_CONFIG_COUNT=[string]($count+1)
    $environment["GIT_CONFIG_KEY_$count"]='safe.directory'
    $environment["GIT_CONFIG_VALUE_$count"]=[IO.Path]::GetFullPath($RepositoryRoot).Replace('\','/')
    foreach ($key in $environment.Keys) {
        $include=@($Config.shell_environment_policy.include_only | Where-Object { $_ })
        if ($include.Count -and -not @($include | Where-Object { $key -clike $_ }).Count) { throw "Shell environment policy filters $key; cannot verify worker Git trust." }
    }
    return $environment
}

function Get-WorkflowBenchmarkShellOverrides($Environment) {
    return ,(@('-c','sandbox_mode="workspace-write"','-c','sandbox_workspace_write.network_access=false','-c','windows.sandbox="elevated"')+@(foreach ($key in $Environment.Keys | Sort-Object) {
        '-c';'shell_environment_policy.set.'+$key+'='+([string]$Environment[$key] | ConvertTo-Json -Compress)
    }))
}

function Get-WorkflowBenchmarkToolPath($UnityDependency) {
    $paths=@($env:PATH -split [regex]::Escape([string][IO.Path]::PathSeparator) | Where-Object {
        $_ -and -not (Test-Path -LiteralPath (Join-Path $_.Trim('"') 'unity.exe') -PathType Leaf)
    })
    if ($UnityDependency) { $paths=@((Split-Path $UnityDependency.path))+$paths }
    return $paths -join [IO.Path]::PathSeparator
}

function Get-WorkflowBenchmarkEditorSession($Root) {
    $status=& (Join-Path $PSScriptRoot 'invoke-agent-context.ps1') -UnityProjectRoot $Root -Operation editorStatus -TimeoutSeconds 10 -DisableCliRecovery
    if (-not $status.success -or -not $status.runtimeFresh -or -not $status.editorSessionId -or
        -not $status.projectPath -or -not (Test-AgentPathEqual $status.projectPath $Root) -or $status.activeSceneIsDirty -ne $false) {
        throw 'Live benchmark preflight requires a responsive idle Editor, a clean active scene, and a verified bridge session for this project.'
    }
    return $status.editorSessionId
}

function Get-WorkflowBenchmarkEditorResponses($Directory, $Seen, $Root, $Session, [string[]]$AssetPaths) {
    foreach ($file in Get-ChildItem -LiteralPath $Directory -Filter '*.response.json' -File | Sort-Object Name) {
        if (-not $Seen.Add($file.Name)) { continue }
        $response=Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json -AsHashtable
        $paths=@($response.contentIdentities | ForEach-Object path)
        $dirty=$response.activeSceneIsDirty -ne $false -or @($response.contentIdentities | Where-Object dirty).Count -gt 0
        $eligible=$response.schemaVersion -ceq '3.0' -and $response.editorSessionId -ceq $Session -and
            $response.projectPath -and (Test-AgentPathEqual $response.projectPath $Root) -and
            $response.success -eq $true -and $response.provenance -cin @('live','cached') -and -not $dirty -and
            $file.Name -ceq "$($response.request.requestId).response.json" -and
            $response.request.operation -cin @('sceneIndex','findObjects','assetIndex','objectDetails','batchObjectDetails','assetDetails','prefabQuery','prefabDetails','referenceSearch','compareObjects','compareScenes','descendantComponents','sceneWiringSummary') -and
            @($paths | Where-Object { $_ -cin $AssetPaths }).Count -gt 0
        @{requestId=$response.request.requestId;operation=$response.request.operation;provenance=$response.provenance;paths=$paths;dirty=$dirty;eligible=$eligible}
    }
}

function Test-WorkflowBenchmarkGitAccess($Executable, $Workspace, $Root, $RepositoryRoot, $Revisions, $Overrides, $Environment, $LogPath, $UnityDependency, $SkillPath, $SkillHash, $ExpectedEditorSession) {
    $probe=Join-Path $Workspace 'git-access-probe.ps1'
    $inputData=@{project=$Root;repository=$RepositoryRoot;revisions=@($Revisions)}
    if ($UnityDependency) { $inputData.unityCli=$UnityDependency }
    if ($SkillHash) { $inputData.skillPath=Join-Path $SkillPath 'SKILL.md' }
    if ($ExpectedEditorSession) { $inputData.expectedEditorSession=$ExpectedEditorSession }
    $inputPath=Join-Path $Workspace 'git-access-input.json'
    Write-BenchmarkJson $inputPath $inputData
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'test-workflow-git-access.ps1') -Destination $probe
    $arguments=@('sandbox')+$Overrides+@('--',(Get-Process -Id $PID).Path,'-NoProfile','-File',$probe)
    try { $run=Invoke-BenchmarkWorker $Executable $arguments $Workspace '' $LogPath ($LogPath+'.stderr.txt') 30 $Environment }
    finally { Remove-Item -LiteralPath $probe,$inputPath -ErrorAction SilentlyContinue }
    if ($run.executionStatus -ne 'completed') {
        $reason=[IO.File]::ReadAllText($LogPath+'.stderr.txt')
        if ($reason.Length -gt 1000) { $reason=$reason.Substring(0,1000) }
        throw "Sandbox Git probe failed or unsupported ($($run.executionStatus)). $reason"
    }
    try { $result=Get-Content -LiteralPath $LogPath -Raw | ConvertFrom-Json -AsHashtable } catch { throw 'Sandbox Git probe returned unrecognized output.' }
    if (-not $result.success -or $result.repository -cne $RepositoryRoot -or (ConvertTo-Json -InputObject @($result.revisions) -Compress) -cne (ConvertTo-Json -InputObject @($Revisions) -Compress)) { throw 'Sandbox Git probe did not verify the selected repository and revisions.' }
    if ($UnityDependency -and ($result.unityCli.version -cne $UnityDependency.version -or $result.unityCli.sha256 -cne $UnityDependency.sha256)) { throw 'Sandbox probe did not verify the selected Unity CLI.' }
    if ($SkillHash -and $result.skillSha256 -cne $SkillHash) { throw 'Sandbox probe did not verify the copied skill.' }
    if ($ExpectedEditorSession -and $result.editorSessionId -cne $ExpectedEditorSession) { throw 'Sandbox probe did not verify the same live Editor session as the launcher.' }
    return $result
}

function Get-WorkflowBenchmarkExecArguments($Worker) {
    return ,(@('exec','--cd',$Worker.workspace,'--sandbox','workspace-write','--ignore-user-config','--ignore-rules')+$Worker.overrides)
}

function Invoke-WorkflowBenchmarkSmoke($Executable, $Worker, $Root, $Asset, $Directory, $Condition, $Expected) {
    $scriptPath=Join-Path $Worker.workspace 'worker-smoke.ps1'
    $inputPath=Join-Path $Worker.workspace 'worker-smoke.json'
    $inputData=@{project=$Root;asset=$Asset}
    if ($Condition -eq 'skill') { $inputData.skill=$Worker.skillPath }
    if ($Expected.editorSessionId) { $inputData.liveEditor=$true }
    Write-BenchmarkJson $inputPath $inputData
    [IO.File]::WriteAllText($scriptPath,@'
$ErrorActionPreference='Stop'
$data=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'worker-smoke.json') -Raw | ConvertFrom-Json -AsHashtable
$result=@{projectSha256=(Get-FileHash -LiteralPath (Join-Path $data.project $data.asset)).Hash}
if ($data.skill) {
    $result.skillSha256=(Get-FileHash -LiteralPath (Join-Path $data.skill 'SKILL.md')).Hash
    if ($data.liveEditor) {
        $query=@{assetPath=$data.asset;include=@('hierarchy')} | ConvertTo-Json -Compress
        $asset=& (Join-Path $data.skill 'scripts/invoke-agent-context.ps1') -UnityProjectRoot $data.project -Operation assetDetails -QueryJson $query -TimeoutSeconds 15 -DisableCliRecovery
        if (-not $asset.success -or -not $asset.runtimeFresh -or $asset.activeSceneIsDirty -ne $false) { throw 'Live assetDetails smoke failed.' }
        $result.editorSessionId=$asset.editorSessionId
    } else {
        $asset=& (Join-Path $data.skill 'scripts/invoke-unity-asset-context.ps1') -UnityProjectRoot $data.project -AssetPath $data.asset -MaxGroups 1 | ConvertFrom-Json -AsHashtable
        if (-not $asset.success -or $asset.coverage -eq 'incomplete') { throw 'Saved-state helper failed.' }
        $result.helperSha256=([string]$asset.source.sha256).ToUpperInvariant()
    }
    $result.helperOperation=$asset.operation
}
$result | ConvertTo-Json -Compress
'@)
    $name="smoke-$Condition"
    $log=Join-Path $Directory "$name.jsonl"
    $arguments=(Get-WorkflowBenchmarkExecArguments $Worker)+@('--ephemeral','--json','--skip-git-repo-check','-')
    try {
        $prompt="Run & './worker-smoke.ps1' once via the PowerShell shell tool in the current workspace. This is a sandbox readiness check. Run no other commands. Report success or the tool error."
        $run=Invoke-BenchmarkWorker $Executable $arguments $Worker.workspace $prompt $log (Join-Path $Directory "$name.stderr.txt") 90 $Worker.processEnvironment
    } finally { Remove-Item -LiteralPath $scriptPath,$inputPath -ErrorAction SilentlyContinue }
    $run.condition=$Condition
    $run.transcript="$name.jsonl"
    $run.telemetry=Get-WorkflowBenchmarkTelemetry $log @($Directory) $Worker.workspace $null -ForbidUnityCli:($Condition -eq 'baseline')
    $run.passed=$false
    if ($run.executionStatus -eq 'completed' -and -not $run.telemetry.telemetryFailed -and -not $run.telemetry.violations.Count) {
        try {
            $events=@(Get-Content -LiteralPath $log | ForEach-Object { $_ | ConvertFrom-Json -AsHashtable })
            $commands=@($events | Where-Object { $_.type -eq 'item.completed' -and $_.item.type -eq 'command_execution' })
            if ($commands.Count -eq 1 -and $commands[0].item.exit_code -eq 0 -and $commands[0].item.command -match '\bworker-smoke\.ps1\b') {
                $result=$commands[0].item.aggregated_output | ConvertFrom-Json -AsHashtable
                $run.passed=Test-WorkflowBenchmarkEqual $result $Expected
            }
        } catch { $run.error=$_.Exception.Message }
    }
    return $run
}

function Get-WorkflowBenchmarkPath($Root, [string]$RelativePath) {
    $prefix=[IO.Path]::GetFullPath($Root).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
    $path=[IO.Path]::GetFullPath($RelativePath,$prefix)
    if ([IO.Path]::IsPathRooted($RelativePath) -or -not $path.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) { throw "Path escapes project: $RelativePath" }
    $cursor=$path
    while ($cursor.Length -ge $prefix.Length) {
        if ((Get-Item -LiteralPath $cursor -Force -ErrorAction SilentlyContinue).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked project input: $RelativePath" }
        $cursor=Split-Path $cursor
    }
    return $path
}

function ConvertTo-WorkflowBenchmarkCanonical($Value) {
    if ($Value -is [Collections.IDictionary]) {
        $sorted=[ordered]@{}
        foreach ($key in @($Value.Keys | Sort-Object -CaseSensitive)) { $sorted[$key]=ConvertTo-WorkflowBenchmarkCanonical $Value[$key] }
        return ,$sorted
    }
    if ($Value -is [array]) { return ,@($Value | ForEach-Object { ConvertTo-WorkflowBenchmarkCanonical $_ }) }
    if ($Value -is [ValueType] -and $Value -isnot [bool]) {
        # JSON numbers compare by value; exact serialized spellings remain strings.
        try { return [decimal]::Parse(([decimal]$Value).ToString('G29',[Globalization.CultureInfo]::InvariantCulture),[Globalization.CultureInfo]::InvariantCulture) } catch { }
    }
    return $Value
}

function Test-WorkflowBenchmarkEqual($Left, $Right) {
    return (ConvertTo-Json -InputObject (ConvertTo-WorkflowBenchmarkCanonical $Left) -Depth 90 -Compress) -ceq (ConvertTo-Json -InputObject (ConvertTo-WorkflowBenchmarkCanonical $Right) -Depth 90 -Compress)
}

function Get-WorkflowBenchmarkPointer($Answer, [string]$Pointer) {
    $value=$Answer
    foreach ($part in $Pointer.Substring(1).Split('/')) {
        $key=$part.Replace('~1','/').Replace('~0','~')
        if ($value -is [Collections.IDictionary] -and $value.Contains($key)) { $value=$value[$key] }
        elseif ($value -is [array] -and $key -match '^(0|[1-9][0-9]*)$' -and [long]$key -lt $value.Count) { $value=$value[[int]$key] }
        else { return @{present=$false;value=$null} }
    }
    return @{present=$true;value=$value}
}

function Get-WorkflowBenchmarkContract($Schema, [string]$Pointer='') {
    if ([string]::IsNullOrWhiteSpace($Schema.description)) { throw "Missing answer-contract description at '$Pointer'. Regenerate the workflow pack with descriptions for every schema field and collection item." }
    if ($Schema.Contains('$ref') -or $Schema.Contains('allOf') -or $Schema.Contains('anyOf') -or $Schema.Contains('oneOf')) { throw "Use inline workflow schema fields at '$Pointer' so every contract can be inspected." }
    "- ``$(if ($Pointer) { $Pointer } else { '/' })``: $($Schema.description)"
    foreach ($key in $Schema.properties.Keys | Sort-Object -CaseSensitive) {
        Get-WorkflowBenchmarkContract $Schema.properties[$key] ($Pointer+'/'+$key.Replace('~','~0').Replace('/','~1'))
    }
    if ($Schema.items) { Get-WorkflowBenchmarkContract $Schema.items ($Pointer+'/*') }
}

function Assert-WorkflowBenchmarkSchemaPointer($Schema, [string]$Pointer) {
    if ($Pointer -cmatch '~(?:[^01]|$)') { throw "Invalid JSON pointer escape in '$Pointer'." }
    $node=$Schema
    foreach ($part in $Pointer.Substring(1).Split('/')) {
        $key=$part.Replace('~1','/').Replace('~0','~')
        if ($node.type -eq 'object' -and $node.properties -and $node.properties.Contains($key)) { $node=$node.properties[$key] }
        elseif ($node.type -eq 'array' -and $key -cmatch '^(0|[1-9][0-9]*)$' -and $node.items) { $node=$node.items }
        else { throw "Checked pointer '$Pointer' does not resolve into the response schema. Regenerate the workflow pack." }
    }
}

function Get-WorkflowBenchmarkDifferences($Expected, $Actual, [string]$Pointer, [switch]$Unordered) {
    if (Test-WorkflowBenchmarkEqual $Expected $Actual) { return }
    if ($Expected -is [Collections.IDictionary] -and $Actual -is [Collections.IDictionary]) {
        foreach ($key in @(@($Expected.Keys)+@($Actual.Keys) | Sort-Object -Unique -CaseSensitive)) {
            $path=$Pointer+'/'+$key.Replace('~','~0').Replace('/','~1')
            if (-not $Actual.Contains($key)) { @{pointer=$path;reason='absentField';expected=$Expected[$key];actual=$null} }
            elseif (-not $Expected.Contains($key)) { @{pointer=$path;reason='unexpectedField';expected=$null;actual=$Actual[$key]} }
            else { Get-WorkflowBenchmarkDifferences $Expected[$key] $Actual[$key] $path }
        }
    } elseif ($Expected -is [array] -and $Actual -is [array]) {
        if ($Unordered) {
            # Match complete entries once; diagnostic expansion never changes check counts or grading.
            $remaining=[Collections.Generic.List[int]]::new()
            for ($i=0;$i -lt $Actual.Count;$i++) { $remaining.Add($i) }
            for ($i=0;$i -lt $Expected.Count;$i++) {
                $match=-1
                foreach ($index in $remaining) { if (Test-WorkflowBenchmarkEqual $Expected[$i] $Actual[$index]) { $match=$index;break } }
                if ($match -ge 0) { [void]$remaining.Remove($match) }
                else { @{pointer=$Pointer;expectedIndex=$i;reason='unmatchedExpectedEntry';expected=$Expected[$i];actual=$null} }
            }
            foreach ($index in $remaining) { @{pointer="$Pointer/$index";reason='unmatchedActualEntry';expected=$null;actual=$Actual[$index]} }
        } else {
            for ($i=0;$i -lt [Math]::Max($Expected.Count,$Actual.Count);$i++) {
                if ($i -ge $Actual.Count) { @{pointer="$Pointer/$i";reason='absentEntry';expected=$Expected[$i];actual=$null} }
                elseif ($i -ge $Expected.Count) { @{pointer="$Pointer/$i";reason='unexpectedEntry';expected=$null;actual=$Actual[$i]} }
                else { Get-WorkflowBenchmarkDifferences $Expected[$i] $Actual[$i] "$Pointer/$i" }
            }
        }
    } else { @{pointer=$Pointer;reason='mismatchedValue';expected=$Expected;actual=$Actual} }
}

function Get-WorkflowBenchmarkEvaluation($Turn, $Answer) {
    $diagnostics=@();$checks=@()
    foreach ($check in $Turn.checks) {
        $actual=Get-WorkflowBenchmarkPointer $Answer $check.pointer
        $reason=$null
        if ($check.reviewReason) { $reason='needsReview' }
        elseif (-not $actual.present) { $reason='absentField' }
        else {
            $match=switch ($check.comparison) {
                'exact' { Test-WorkflowBenchmarkEqual $actual.value $check.expected }
                'oneOf' { @($check.expected | Where-Object { Test-WorkflowBenchmarkEqual $actual.value $_ }).Count -gt 0 }
                'unordered' {
                    if ($actual.value -isnot [array] -or $check.expected -isnot [array]) { $false }
                    else {
                        $a=@($actual.value | ForEach-Object { ConvertTo-Json -InputObject (ConvertTo-WorkflowBenchmarkCanonical $_) -Depth 90 -Compress } | Sort-Object -CaseSensitive)
                        $b=@($check.expected | ForEach-Object { ConvertTo-Json -InputObject (ConvertTo-WorkflowBenchmarkCanonical $_) -Depth 90 -Compress } | Sort-Object -CaseSensitive)
                        Test-WorkflowBenchmarkEqual $a $b
                    }
                }
                'numeric' {
                    $number=$actual.value -is [ValueType] -and $actual.value -isnot [bool]
                    $number -and [Math]::Abs([double]$actual.value-[double]$check.expected) -le $check.absoluteTolerance
                }
                default { throw "Unknown comparison: $($check.comparison)" }
            }
            if (-not $match) { $reason='mismatchedValue' }
        }
        $checks+=@{id=$check.id;required=$check.required;passed=($null -eq $reason)}
        if ($reason) {
            $details=@()
            if ($reason -eq 'mismatchedValue' -and $check.comparison -in @('exact','unordered')) { $details=@(Get-WorkflowBenchmarkDifferences $check.expected $actual.value $check.pointer -Unordered:($check.comparison -eq 'unordered')) }
            $diagnostics+=@{checkId=$check.id;pointer=$check.pointer;reason=$reason;required=$check.required;expected=$check.expected;actual=$actual.value;reviewReason=$check.reviewReason;details=$details}
        }
    }
    $required=@($diagnostics | Where-Object required)
    $status=if (@($required | Where-Object reason -eq 'mismatchedValue').Count) { 'incorrect' }
        elseif (@($required | Where-Object reason -eq 'absentField').Count) { 'incomplete' }
        elseif ($required.Count) { 'needsReview' } else { 'correct' }
    return @{status=$status;checks=$checks;diagnostics=$diagnostics}
}

function Assert-WorkflowBenchmarkPack($Pack, $Root) {
    if ($Pack.workflowProtocolVersion -ne 3 -or $Pack.workflowAnswerContractVersion -ne 2) { throw 'Unsupported workflow protocol or answer contract. Regenerate the workflow pack with workflowProtocolVersion=3 and workflowAnswerContractVersion=2, then review its new hash.' }
    if (-not $Pack.scenarios.Count -or -not $Pack.inputs.Count) { throw 'Empty workflow pack.' }
    if ($Pack.Contains('evidenceMode') -and $Pack.evidenceMode -cnotin @('saved','liveEditor')) { throw 'Unknown workflow evidence mode.' }
    if ($Pack.evidenceMode -ceq 'liveEditor' -and $Pack.revisions.Count) { throw 'Live Editor packs cannot contain historical comparisons.' }
    if ($Pack.repositoryRoot -cne (Get-WorkflowBenchmarkRepository $Root)) { throw 'Repository root differs from the prepared pack. Regenerate and review the pack.' }
    foreach ($path in $Pack.inputs.Keys) {
        $full=Get-WorkflowBenchmarkPath $Root $path
        if ((Get-BenchmarkHash $full) -cne $Pack.inputs[$path]) { throw "Reviewed input changed: $path" }
    }
    foreach ($revision in $Pack.revisions) {
        $resolved=& git -C $Root rev-parse --verify "$revision^{commit}" 2>$null
        if ($LASTEXITCODE -ne 0 -or ($resolved -join '').Trim() -cne $revision) { throw "Unavailable pinned revision: $revision" }
    }
    $ids=@{}
    foreach ($scenario in $Pack.scenarios) {
        if ($scenario.id -notmatch '^[a-zA-Z0-9_-]+$' -or $ids.ContainsKey($scenario.id) -or $scenario.turns.Count -ne 3) { throw 'Each scenario needs a unique safe ID and exactly three turns.' }
        $ids[$scenario.id]=$true
        foreach ($path in $scenario.assetPaths) { $null=Get-WorkflowBenchmarkPath $Root $path }
        if ($Pack.evidenceMode -ceq 'liveEditor' -and -not @($scenario.assetPaths | Where-Object { $_ -match '^Assets/.+\.(unity|prefab|asset)$' -and $Pack.inputs.Contains($_) }).Count) {
            throw "Live workflow '$($scenario.id)' needs a hashed Unity asset under Assets/."
        }
        foreach ($turn in $scenario.turns) {
            if (-not $turn.prompt -or -not $turn.responseSchema -or -not @($turn.checks | Where-Object required).Count) { throw 'Each turn needs a prompt, response schema and required checks.' }
            if ($turn.responseSchema.type -ne 'object' -or -not $turn.responseSchema.properties.answer -or -not $turn.responseSchema.properties.facts) { throw 'Response schema must contain prose answer and structured facts.' }
            $null=@(Get-WorkflowBenchmarkContract $turn.responseSchema)
            $checkIds=@{}
            foreach ($check in $turn.checks) {
                if (-not $check.id -or $checkIds.ContainsKey($check.id) -or $check.pointer -notmatch '^/facts(?:/|$)' -or $check.comparison -notin @('exact','oneOf','unordered','numeric') -or $check.required -isnot [bool]) { throw 'Invalid or duplicate fact check.' }
                $checkIds[$check.id]=$true
                Assert-WorkflowBenchmarkSchemaPointer $turn.responseSchema $check.pointer
                if (-not $check.Contains('expected') -or -not @($check.evidence).Count) { throw 'Every check needs expected facts and independent evidence.' }
                if ($check.comparison -eq 'numeric' -and ($check.absoluteTolerance -isnot [ValueType] -or $check.absoluteTolerance -is [bool] -or $check.absoluteTolerance -lt 0)) { throw 'Numeric checks require an explicit nonnegative absolute tolerance.' }
                foreach ($evidence in $check.evidence) {
                    if (-not $evidence.quote) { throw 'Evidence needs a literal source quotation.' }
                    $full=Get-WorkflowBenchmarkPath $Root $evidence.path
                    if ($evidence.source -eq 'revision') {
                        if ($evidence.revision -notin $Pack.revisions) { throw 'Evidence revision must be pinned.' }
                    } elseif ($evidence.source -ne 'worktree' -or -not $Pack.inputs.Contains($evidence.path)) { throw 'Worktree evidence must be hashed.' }
                }
            }
        }
    }
}

function Get-WorkflowBenchmarkInstructions($Root, $Pack) {
    $Root=ConvertTo-AgentFullPath $Root
    $gitRoot=(& git -C $Root rev-parse --show-toplevel).Trim()
    if ($LASTEXITCODE -ne 0) { throw 'Cannot resolve repository instructions.' }
    $gitRoot=ConvertTo-AgentFullPath $gitRoot
    $comparison=Get-AgentPathComparison
    if (-not $Root.Equals($gitRoot,$comparison)) { [void](Assert-AgentPathWithinRoot $gitRoot $Root) }
    $paths=@();$cursor=$Root
    while ($cursor) {
        $paths+=Join-Path $cursor 'AGENTS.md'
        if ($cursor.Equals($gitRoot,$comparison)) { break }
        $cursor=Split-Path $cursor
    }
    $assets=@($Pack.inputs.Keys)+@($Pack.scenarios | ForEach-Object { $_.assetPaths })
    foreach ($asset in @($assets | Sort-Object -Unique)) {
        $cursor=Split-Path (Get-WorkflowBenchmarkPath $Root $asset)
        while ($cursor -and -not $cursor.Equals($Root,$comparison)) { $paths+=Join-Path $cursor 'AGENTS.md';$cursor=Split-Path $cursor }
    }
    $hashes=[ordered]@{};$texts=@()
    foreach ($path in @($paths | Sort-Object -Unique)) {
        $hashes[$path]=$null
        if (Test-Path -LiteralPath $path -PathType Leaf) { $hashes[$path]=Get-BenchmarkHash $path;$texts+="Instructions from ${path}:`n$([IO.File]::ReadAllText($path))" }
    }
    return @{hashes=$hashes;text=($texts -join "`n`n")}
}

function Get-WorkflowBenchmarkPayload($SkillRoot) {
    $rootItem=Get-Item -LiteralPath $SkillRoot -Force
    if (-not $rootItem.PSIsContainer -or ($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Skill payload root must be a regular directory.' }
    $payload=[ordered]@{}
    foreach ($item in Get-ChildItem -LiteralPath $SkillRoot -Recurse -Force | Sort-Object FullName) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked skill payload entry: $($item.FullName)" }
        if (-not $item.PSIsContainer) { $payload[[IO.Path]::GetRelativePath($SkillRoot,$item.FullName)]=Get-BenchmarkHash $item.FullName }
    }
    if (-not $payload.Contains('SKILL.md')) { throw 'Skill payload is missing SKILL.md.' }
    return $payload
}

function Get-WorkflowBenchmarkSnapshot($Root, $Pack, $PackPath, $SkillRoot) {
    $payload=Get-WorkflowBenchmarkPayload $SkillRoot
    $project=Get-BenchmarkProjectState $Root
    $index=@(& git -C $Root ls-files --stage)
    if ($LASTEXITCODE -ne 0) { throw 'Cannot fingerprint the Git index.' }
    return @{project=(Get-BenchmarkStateFingerprint $project);head=$project.head;dirty=$project.dirty;index=(Get-BenchmarkStateFingerprint $index);instructions=(Get-WorkflowBenchmarkInstructions $Root $Pack).hashes;payload=$payload;pack=(Get-BenchmarkHash $PackPath)}
}

function New-WorkflowBenchmarkPrompt($Root, $Scenario, $Turn, $Instructions, $Condition, $SkillPath, [int]$TurnNumber, $UnityDependency, [switch]$LiveEditor) {
    $conditionText=if ($Condition -eq 'skill') { "Use the unity-scene-context skill at '$SkillPath/SKILL.md'. Follow its saved-state workflows. Pass '$($UnityDependency.path)' as -UnityCliPath when the helper supports it. No Editor or bridge queries are needed." }
        else { 'Use ordinary shell, Git, and file tools. Unity Scene Context and Unity CLI are excluded. Do not use skill files, Unity-specific analysis helpers, exporter code under Assets/Editor/AgentContext, or generated context.' }
    $sourceRule='Use saved working-tree bytes unless the question explicitly selects pinned Git revisions. You may read project YAML and C#, run ordinary installed executables, and create analysis scripts only in your current scratch directory.'
    $heading='Read-only saved-state Unity workflow.'
    $restrictions='Do not modify, save, stage, install, prune, or delete project content. Do not use live/unsaved state, MCPs, web tools, other skills, subagents, or other Codex sessions.'
    if ($LiveEditor) {
        $heading='Read-only Unity workflow.'
        $restrictions='Do not modify, save, stage, install, prune, or delete project content. Do not use MCPs, web tools, other skills, subagents, or other Codex sessions.'
        if ($Condition -eq 'skill') {
            $conditionText="Use the unity-scene-context skill at '$SkillPath/SKILL.md'. Follow its live Editor workflow. Pass '$($UnityDependency.path)' as -UnityCliPath when the helper supports it."
            $sourceRule='Use the responsive Editor for scene, prefab, and serialized asset evidence. Start with a focused Editor query and reuse exact evidence from earlier turns. Read supporting C# only when relevant. If the bridge is unavailable, report the failure.'
            $editorRule='Use only clean Editor content from this checkout. Do not switch to YAML or saved helpers during measurement.'
        } else {
            $sourceRule='Use the saved project YAML and relevant C# in the selected checkout. Run ordinary installed executables and create analysis scripts only in your current scratch directory.'
            $editorRule='Do not use the Editor or its generated context.'
        }
    }
    $provenance=if ($LiveEditor) { 'saved = saved working-tree bytes; liveEditor = evidence from the responsive Editor against the clean checkout.' }
        else { 'saved = saved working-tree bytes; staged = Git index bytes; revision = pinned Git revision bytes.' }
    return @"
$heading Project: $Root
Scenario: $($Scenario.id). Turn: $TurnNumber of 3.
$sourceRule
$(if ($LiveEditor) { "$editorRule`n" })$restrictions Do not read benchmark packs, answer keys, reports, sibling workspaces, or pre-existing generated context. Do not read Git commit messages for the selected change-summary scenario; derive the summary from changes.
Repository instructions:
$Instructions
Benchmark instruction precedence reminder: $(Get-BenchmarkInstructionPrecedence)
$conditionText
Return a JSON object with a normal prose 'answer' and structured 'facts' matching the supplied response schema. Report uncertainty honestly; do not guess identities or claim play-mode validation. Raw YAML quotations are not required.
Public answer contract (version 2; identical in both conditions):
Keep explanations in answer. facts must use only the declared representations, without annotations or explanatory labels.
Public provenance vocabulary: $provenance Select the source you inspected; this vocabulary does not select an answer.
$(@(Get-WorkflowBenchmarkContract $Turn.responseSchema) -join "`n")
$($Scenario.brief)
Question:
$($Turn.prompt)
"@
}

function Get-WorkflowBenchmarkSession($LogPath, $ExpectedSession) {
    $events=@([IO.File]::ReadLines($LogPath) | ForEach-Object { $_ | ConvertFrom-Json -AsHashtable })
    $started=@($events | Where-Object type -eq 'thread.started')
    $completed=@($events | Where-Object type -eq 'turn.completed')
    $sessionGuid=[guid]::Empty
    if ($started.Count -ne 1 -or $completed.Count -ne 1 -or -not [guid]::TryParse([string]$started[0].thread_id,[ref]$sessionGuid)) { throw 'Expected exactly one UUID session identity and one completed turn per invocation.' }
    if ($ExpectedSession -and $started[0].thread_id -cne $ExpectedSession) { throw 'Resumed worker changed session identity.' }
    return $started[0].thread_id
}

function Get-WorkflowBenchmarkTelemetry($LogPath, $ForbiddenPaths, $WorkspacePath, $PreviousTelemetry, [switch]$ForbidUnityCli) {
    try { $telemetry=Get-BenchmarkTelemetry $LogPath $ForbiddenPaths -WorkspacePath $WorkspacePath -RecognizeRgExclusions }
    catch { $telemetry=@{telemetryFailed=$true;violations=@();telemetryError=$_.Exception.Message} }
    $telemetry.cumulativeUsage=$null;$telemetry.usage=$null;$telemetry.sessionId=$null
    $telemetry.helperResponses=@{complete=0;partial=0;failedIncomplete=0;unknown=0}
    $telemetry.unityCliVersions=@()
    $telemetry.wholeAssetReads=@()
    $telemetry.largeToolOutputs=@()
    try {
        $events=@([IO.File]::ReadLines($LogPath) | ForEach-Object { $_ | ConvertFrom-Json -AsHashtable })
        $completed=@($events | Where-Object type -eq 'turn.completed')
        # Keep the unmodified CLI counters even when validation rejects them.
        $telemetry.cumulativeUsage=if ($completed.Count -eq 1) { $completed[0].usage } else { @($completed | ForEach-Object usage) }
        foreach ($event in $events | Where-Object { $_.type -eq 'item.completed' -and $_.item.type -eq 'command_execution' }) {
            $command=$event.item.command
            $outputBytes=[Text.Encoding]::UTF8.GetByteCount([string]$event.item.aggregated_output)
            if ($outputBytes -ge 64KB) { $telemetry.largeToolOutputs+=@{command=$command;outputBytes=$outputBytes} }
            if ($command -match '(?i)\bGet-Content\b[^;|\r\n]*\.(?:prefab|unity|asset)\b' -and
                $command -notmatch '(?i)[|;]|-(?:Head|Tail|TotalCount)\b' -and $outputBytes -ge 64KB) {
                $telemetry.wholeAssetReads+=@{command=$command;outputBytes=$outputBytes}
            }
            if ($ForbidUnityCli -and $event.item.command -match '\bunity(?:\.exe)?["'']?\s+(?:vcs|commands|pipeline|editor|skill|--version)\b') {
                $telemetry.violations+= 'Control command attempted to use Unity CLI'
            }
            $classification='unknown'
            try {
                $result=$event.item.aggregated_output | ConvertFrom-Json -AsHashtable
                if ($result -is [Collections.IDictionary] -and $result.serializedAnalysisVersion -ceq '1.0' -and $result.success -is [bool]) {
                    if ($result.cliVersion) { $telemetry.unityCliVersions+= [string]$result.cliVersion }
                    if ($ForbidUnityCli) { $telemetry.violations+= 'Control returned Unity Scene Context helper output' }
                    if (-not $result.success -or $result.coverage -ceq 'incomplete') { $classification='failedIncomplete' }
                    elseif ($result.coverage -ceq 'complete') { $classification='complete' }
                    elseif ($result.coverage -ceq 'partial') { $classification='partial' }
                }
            } catch { }
            $telemetry.helperResponses[$classification]++
        }
        $telemetry.sessionId=Get-WorkflowBenchmarkSession $LogPath $PreviousTelemetry.sessionId
        if ($telemetry.telemetryFailed) { throw 'Missing or invalid usage/events.' }
        if ($PreviousTelemetry -and ($PreviousTelemetry.telemetryFailed -or -not $PreviousTelemetry.usage)) { throw 'Previous turn has no verified usage.' }
        $usage=@{}
        foreach ($key in @('input_tokens','cached_input_tokens','output_tokens','reasoning_output_tokens')) {
            $required=$key -ne 'reasoning_output_tokens'
            $current=$telemetry.cumulativeUsage[$key]
            $previous=if ($PreviousTelemetry) { $PreviousTelemetry.cumulativeUsage[$key] } else { 0L }
            if ($null -eq $current -and -not $required) { $usage[$key]=$null;continue }
            if (-not $required -and $PreviousTelemetry -and $null -eq $previous) { $usage[$key]=$null;continue }
            if ($current -isnot [long] -and $current -isnot [int] -and $current -isnot [bigint]) { throw "Missing or noninteger cumulative counter: $key" }
            if ($current -lt 0 -or $current -gt [long]::MaxValue -or ($PreviousTelemetry -and $null -eq $previous) -or $current -lt $previous) { throw "Missing or decreasing cumulative counter: $key" }
            $usage[$key]=[long]$current-[long]$previous
        }
        if ($usage.cached_input_tokens -gt $usage.input_tokens -or $telemetry.cumulativeUsage.cached_input_tokens -gt $telemetry.cumulativeUsage.input_tokens) { throw 'Cached input exceeds input usage.' }
        if ($null -ne $usage.reasoning_output_tokens -and $usage.reasoning_output_tokens -gt $usage.output_tokens) { throw 'Reasoning output exceeds output usage.' }
        $telemetry.usage=$usage
    } catch { $telemetry.telemetryFailed=$true;$telemetry.telemetryError=$_.Exception.Message }
    return $telemetry
}

function Get-WorkflowBenchmarkTotals($Turns) {
    $inputTokens=($Turns.telemetry.usage.input_tokens | Measure-Object -Sum).Sum
    $cachedInputTokens=($Turns.telemetry.usage.cached_input_tokens | Measure-Object -Sum).Sum
    return @{inputTokens=$inputTokens;cachedInputTokens=$cachedInputTokens;uncachedInputTokens=$inputTokens-$cachedInputTokens;outputTokens=($Turns.telemetry.usage.output_tokens | Measure-Object -Sum).Sum;workerMs=($Turns.elapsedMs | Measure-Object -Sum).Sum;missingUsage=@($Turns | Where-Object { -not $_.telemetry.usage }).Count
        commandCalls=($Turns.telemetry.toolCalls | Measure-Object -Sum).Sum;toolOutputBytes=($Turns.telemetry.toolOutputBytes | Measure-Object -Sum).Sum
        largeToolOutputs=@($Turns | ForEach-Object { $_.telemetry.largeToolOutputs }).Count
        wholeAssetReads=@($Turns | ForEach-Object { $_.telemetry.wholeAssetReads }).Count}
}

function Set-WorkflowBenchmarkTurnGrade($Run, $Turn, $AnswerPath) {
    $answer=$null
    try { $answer=Get-Content -LiteralPath $AnswerPath -Raw | ConvertFrom-Json -AsHashtable } catch { }
    $evaluation=Get-WorkflowBenchmarkEvaluation $Turn $answer
    $Run.answerGrade=$evaluation.status
    $Run.answerDiagnostics=$evaluation.diagnostics
    $Run.checks=$evaluation.checks
    if ($Run.status -ne 'completed') { return }
    $Run.status=$evaluation.status
    if ($null -eq $answer -or -not (Test-Json -Json (ConvertTo-Json -InputObject $answer -Depth 90) -Schema (ConvertTo-Json -InputObject $Turn.responseSchema -Depth 90) -ErrorAction SilentlyContinue)) {
        $Run.status=if ($evaluation.status -eq 'incorrect') { 'incorrect' } else { 'incomplete' }
        $Run.error='Answer does not match the public response schema.'
        $Run.answerDiagnostics+=@{checkId='responseSchema';pointer='/';reason='invalidAnswerShape';required=$true;expected=$Turn.responseSchema;actual=$answer}
    }
}

function Get-WorkflowBenchmarkConversationStatus($Turns) {
    foreach ($status in @('timeout','executionFailure','invalid','incorrect','incomplete','needsReview')) {
        if ($Turns.status -contains $status) { return $status }
    }
    if ($Turns.Count -ne 3 -or @($Turns | Where-Object status -ne 'correct').Count) { return 'incomplete' }
    return 'correct'
}

function Write-WorkflowBenchmarkReport($Directory, $Report) {
    $validated=@(foreach ($group in @($Report.conversations | Group-Object scenarioId,repetition)) {
        $a=@($group.Group | Where-Object condition -eq 'baseline');$b=@($group.Group | Where-Object condition -eq 'skill')
        if ($a.Count -ne 1 -or $b.Count -ne 1 -or -not $a[0].pairValidated -or -not $b[0].pairValidated -or
            $a[0].turns.Count -ne 3 -or $b[0].turns.Count -ne 3 -or
            @($group.Group.turns | Where-Object { $_.status -in @('invalid','executionFailure','timeout') -or -not $_.telemetry.usage }).Count) { continue }
        $x=Get-WorkflowBenchmarkTotals $a[0].turns;$y=Get-WorkflowBenchmarkTotals $b[0].turns
        @{scenarioId=$a[0].scenarioId;repetition=$a[0].repetition;baseline=$x;skill=$y;baselineInputTokens=$x.inputTokens;skillInputTokens=$y.inputTokens;inputTokenSavingsPercent=(Get-BenchmarkSavings $x.inputTokens $y.inputTokens);tokenSavingsPercent=(Get-BenchmarkSavings ($x.inputTokens+$x.outputTokens) ($y.inputTokens+$y.outputTokens));timeSavingsPercent=(Get-BenchmarkSavings $x.workerMs $y.workerMs);bothCorrect=($a[0].status -eq 'correct' -and $b[0].status -eq 'correct')}
    })
    $Report.pairs=@($validated | Where-Object bothCorrect)
    if ($Report.evidenceMode -eq 'liveEditor') {
        $Report.validatedPairs=$validated
        $Report.validatedInputTokenSavings=Get-BenchmarkDistribution @($validated | ForEach-Object inputTokenSavingsPercent)
    }
    $Report.tokenSavings=Get-BenchmarkDistribution @($Report.pairs | ForEach-Object tokenSavingsPercent)
    $Report.inputTokenSavings=Get-BenchmarkDistribution @($Report.pairs | ForEach-Object inputTokenSavingsPercent)
    $Report.pairedInputTokens=@{baseline=($Report.pairs.baselineInputTokens | Measure-Object -Sum).Sum;skill=($Report.pairs.skillInputTokens | Measure-Object -Sum).Sum}
    $Report.pairedInputTokens.savingsPercent=Get-BenchmarkSavings $Report.pairedInputTokens.baseline $Report.pairedInputTokens.skill
    $Report.timeSavings=Get-BenchmarkDistribution @($Report.pairs | ForEach-Object timeSavingsPercent)
    $Report.conditionSummary=@(foreach ($condition in @('baseline','skill')) {
        $conversations=@($Report.conversations | Where-Object condition -eq $condition)
        $turns=@($conversations | ForEach-Object { $_.turns })
        $totals=Get-WorkflowBenchmarkTotals $turns
        $totals.condition=$condition;$totals.attempted=$conversations.Count;$totals.correct=@($conversations | Where-Object status -eq 'correct').Count
        $totals.firstTurn=Get-WorkflowBenchmarkTotals @($turns | Where-Object number -eq 1)
        $totals.followUps=Get-WorkflowBenchmarkTotals @($turns | Where-Object number -gt 1)
        $totals.correctTurns=@($turns | Where-Object status -eq 'correct').Count
        $totals.requiredChecks=@($turns.checks | Where-Object required).Count
        $totals.passedRequiredChecks=@($turns.checks | Where-Object { $_.required -and $_.passed }).Count
        $totals.helperResponses=@{}
        foreach ($kind in @('complete','partial','failedIncomplete','unknown')) { $totals.helperResponses[$kind]=($turns | ForEach-Object { if ($_.telemetry.helperResponses) { $_.telemetry.helperResponses[$kind] } } | Measure-Object -Sum).Sum }
        $totals.observedUnityCliVersions=@($turns | ForEach-Object { $_.telemetry.unityCliVersions } | Sort-Object -Unique)
        $totals
    })
    $Report.workflowSummary=@(foreach ($group in @($Report.conversations | Group-Object scenarioId,condition)) {
        $sample=$group.Group[0]
        @{scenarioId=$sample.scenarioId;condition=$sample.condition;attempted=$group.Count;correct=@($group.Group | Where-Object status -eq 'correct').Count;turns=@(foreach ($number in 1..3) {
            $turns=@($group.Group | ForEach-Object { $_.turns } | Where-Object number -eq $number)
            @{number=$number;attempted=$turns.Count;correct=@($turns | Where-Object status -eq 'correct').Count}
        })}
    })
    Write-BenchmarkJson (Join-Path $Directory 'report.json') $Report
    $token=if ($Report.pairs.Count) { "$($Report.tokenSavings.median)%" } else { 'N/A — no correct validated pairs' }
    $inputToken=if ($null -ne $Report.inputTokenSavings.median) { "$($Report.inputTokenSavings.median)%" } else { 'N/A' }
    $pairedInput=if ($null -ne $Report.pairedInputTokens.savingsPercent) { "$([Math]::Round($Report.pairedInputTokens.savingsPercent,2))%" } else { 'N/A' }
    $time=if ($Report.pairs.Count) { "$($Report.timeSavings.median)%" } else { 'N/A — no correct validated pairs' }
    $lines=@('# Unity workflow benchmark','',"Status: $($Report.status). Correct validated pairs: $($Report.pairs.Count).",'')
    if ($Report.evidenceMode -eq 'liveEditor') {
        $responses=@($Report.conversations | ForEach-Object turns | ForEach-Object editorResponses | Where-Object eligible)
        $lines+=@("Live Editor session $($Report.editorSessionId). Reviewed-asset responses: $(@($responses | Where-Object provenance -eq 'live').Count) computed, $(@($responses | Where-Object provenance -eq 'cached').Count) reused by the exporter.",'')
        $allValidSavings=if ($Report.validatedPairs.Count) { "$($Report.validatedInputTokenSavings.median)%" } else { 'N/A' }
        $lines+=@("Median input token savings for all complete, operationally validated pairs (n=$($Report.validatedPairs.Count), including incorrect answers): $allValidSavings.",'')
    }
    $lines+=@(
        'Verified factual/checklist accuracy, including exact-output compliance. Prose usefulness and unsupported narrative claims are unscored.',
        'Strict conversation success requires all required checks and schema compliance on all three turns, valid execution/isolation, and final pair validation. One failed turn prevents conversation success.',
        "Workflow protocol: $($Report.workflowProtocolVersion). Workflow answer contract: $($Report.workflowAnswerContractVersion). Report format: $($Report.benchmarkReportVersion). Disclose these revisions when comparing older batches.",
        "Treatment preflight: Unity CLI $($Report.unityDependencies.version), Pipeline $($Report.unityDependencies.pipelineVersion). Observed CLI versions in saved helper responses: $($Report.conditionSummary[1].observedUnityCliVersions -join ', ').",
        'Pilot of selected workflows; shared machine/prompt caches. Audited isolation is not an OS read boundary.',
        'Tokens = input + output; cached input is already included. Usage is the verified per-turn delta of cumulative session counters. All totals include known unsuccessful-attempt usage; missing or invalid usage is not estimated.',
        "Median successful-pair input token savings (n=$($Report.inputTokenSavings.count)): $inputToken. Median successful-pair total token savings (n=$($Report.pairs.Count)): $token. Median successful-pair worker-time savings (n=$($Report.pairs.Count)): $time.",'',
        "Aggregate input token savings across successful pairs: $pairedInput (control $($Report.pairedInputTokens.baseline), treatment $($Report.pairedInputTokens.skill)).",'',
        "Preparation: $($Report.preparationMs) ms. Grading: $($Report.gradingMs) ms. Input checks and orchestration are outside worker timing.",'',
        '## All-attempt usage and accuracy', '',
        '| Condition | Conversations | Correct | Correct turns | Required checks passed | All-attempt tokens | Cached input | All-attempt worker ms | Missing usage |',
        '|---|---:|---:|---:|---:|---:|---:|---:|---:|')
    foreach ($s in $Report.conditionSummary) { $lines+="| $($s.condition) | $($s.attempted) | $($s.correct) | $($s.correctTurns) | $($s.passedRequiredChecks)/$($s.requiredChecks) | $($s.inputTokens+$s.outputTokens) | $($s.cachedInputTokens) | $($s.workerMs) | $($s.missingUsage) |" }
    $lines+=@('', '| Condition | Input tokens | Uncached input | Output tokens | Commands | Tool output bytes | Outputs ≥64 KiB | Observed whole-asset reads |', '|---|---:|---:|---:|---:|---:|---:|---:|')
    foreach ($s in $Report.conditionSummary) { $lines+="| $($s.condition) | $($s.inputTokens) | $($s.uncachedInputTokens) | $($s.outputTokens) | $($s.commandCalls) | $($s.toolOutputBytes) | $($s.largeToolOutputs) | $($s.wholeAssetReads) |" }
    if ($Report.smokes.Count) {
        $lines+=@('', '## Unscored model smoke checks', '', '| Condition | Passed | Input tokens | Cached input | Output tokens |', '|---|---|---:|---:|---:|')
        foreach ($s in $Report.smokes) { $lines+="| $($s.condition) | $($s.passed) | $($s.telemetry.usage.input_tokens) | $($s.telemetry.usage.cached_input_tokens) | $($s.telemetry.usage.output_tokens) |" }
    }
    $artifactPrefix=''
    if ($Report.replaySource) {
        $artifactPrefix=[IO.Path]::GetRelativePath($Directory,$Report.replaySource).Replace('\','/')+'/'
        $lines+=@('', "Offline replay of report format $($Report.sourceReportVersion). Original logs and report were preserved.")
    }
    $lines+=@('', '| Condition | First-turn tokens | Follow-up tokens | First-turn ms | Follow-up ms |', '|---|---:|---:|---:|---:|')
    foreach ($s in $Report.conditionSummary) { $lines+="| $($s.condition) | $($s.firstTurn.inputTokens+$s.firstTurn.outputTokens) | $($s.followUps.inputTokens+$s.followUps.outputTokens) | $($s.firstTurn.workerMs) | $($s.followUps.workerMs) |" }
    $lines+=@('', '## Helper response observations', '', 'Recognized serialized-analysis envelopes only. Combined or unrecognized command output is unknown. These counts do not affect grading and are not retry or fallback counts.', '', '| Condition | Complete | Partial | Failed/incomplete | Unknown |', '|---|---:|---:|---:|---:|')
    foreach ($s in $Report.conditionSummary) { $lines+="| $($s.condition) | $($s.helperResponses.complete) | $($s.helperResponses.partial) | $($s.helperResponses.failedIncomplete) | $($s.helperResponses.unknown) |" }
    $lines+=@('', '## Accuracy by workflow', '', '| Workflow | Condition | Correct conversations | Turn 1 correct | Turn 2 correct | Turn 3 correct |', '|---|---|---:|---:|---:|---:|')
    foreach ($s in $Report.workflowSummary) { $lines+="| $($s.scenarioId) | $($s.condition) | $($s.correct)/$($s.attempted) | $($s.turns[0].correct)/$($s.turns[0].attempted) | $($s.turns[1].correct)/$($s.turns[1].attempted) | $($s.turns[2].correct)/$($s.turns[2].attempted) |" }
    $lines+=@('', '## Successful pairs contributing savings', '', 'Counts show control / treatment.', '', '| Workflow | Repeat | Input | Uncached input | Output | Tool output bytes | Input savings % | Total token savings % | Worker-time savings % |', '|---|---:|---:|---:|---:|---:|---:|---:|---:|')
    foreach ($pair in $Report.pairs) { $lines+="| $($pair.scenarioId) | $($pair.repetition) | $($pair.baseline.inputTokens) / $($pair.skill.inputTokens) | $($pair.baseline.uncachedInputTokens) / $($pair.skill.uncachedInputTokens) | $($pair.baseline.outputTokens) / $($pair.skill.outputTokens) | $($pair.baseline.toolOutputBytes) / $($pair.skill.toolOutputBytes) | $($pair.inputTokenSavingsPercent) | $($pair.tokenSavingsPercent) | $($pair.timeSavingsPercent) |" }
    if (-not $Report.pairs.Count) { $lines+='No workflow contributed a successful validated pair.' }
    $lines+=@('', '## Conversations and turns', '', '| Workflow | Repeat | Condition | Conversation | Turn | Status | Tokens | Cached input | Worker ms | Outputs ≥64 KiB | Whole-asset reads | Answer | Prompt | Transcript |', '|---|---:|---|---|---:|---|---:|---:|---:|---:|---:|---|---|---|')
    foreach ($c in $Report.conversations) {
        foreach ($t in $c.turns) {
            $tokens=if ($t.telemetry.usage) { $t.telemetry.usage.input_tokens+$t.telemetry.usage.output_tokens } else { 'missing' }
            $lines+="| $($c.scenarioId) | $($c.repetition) | $($c.condition) | $($c.status) | $($t.number) | $($t.status) | $tokens | $($t.telemetry.usage.cached_input_tokens) | $($t.elapsedMs) | $($t.telemetry.largeToolOutputs.Count) | $($t.telemetry.wholeAssetReads.Count) | [answer]($artifactPrefix$($t.answerPath)) | [prompt]($artifactPrefix$($t.promptPath)) | [transcript]($artifactPrefix$($t.transcript)) |"
        }
    }
    $lines+=@('', '## Failure details', '')
    foreach ($c in $Report.conversations | Where-Object status -ne 'correct') {
        $lines+=@('', "### $($c.scenarioId), repeat $($c.repetition), $($c.condition): $($c.status)", '')
        if ($c.error) { $lines+=$c.error }
        foreach ($t in $c.turns) {
            foreach ($d in $t.answerDiagnostics) {
                $label=switch ($d.reason) { 'mismatchedValue' { 'Value mismatch against the declared representation; this alone does not establish a factual misunderstanding' } 'invalidAnswerShape' { 'Schema failure: answer does not match the public response schema' } default { $d.reason } }
                $lines+="- Turn $($t.number), $($d.checkId) ($($d.pointer)): $label. [Answer]($artifactPrefix$($t.answerPath))."
                foreach ($detail in $d.details) {
                    $expected=ConvertTo-Json -InputObject $detail.expected -Depth 90 -Compress
                    $actual=ConvertTo-Json -InputObject $detail.actual -Depth 90 -Compress
                    $entry=if ($detail.Contains('expectedIndex')) { " (expected index $($detail.expectedIndex))" } else { '' }
                    $lines+="  - $($detail.pointer)$entry`: $($detail.reason); expected ``$($expected.Replace('|','\|'))``; actual ``$($actual.Replace('|','\|'))``."
                }
            }
            foreach ($v in $t.telemetry.violations) { $lines+="- Turn $($t.number), isolation: $v" }
            if ($t.status -in @('executionFailure','timeout','invalid')) { $lines+="- Turn $($t.number): $($t.status). $($t.error)" }
        }
    }
    if ($Report.error) { $lines+=@('', "Batch error: $($Report.error)") }
    [IO.File]::WriteAllLines((Join-Path $Directory 'report.md'),$lines,[Text.UTF8Encoding]::new($false))
}

Export-ModuleMember -Function *-WorkflowBenchmark*
