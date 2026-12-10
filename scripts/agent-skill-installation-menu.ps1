#requires -Version 7.6
#requires -PSEdition Core
# Dot-sourced by install-agent-skill.ps1 after it selects interactive mode.

function Read-SkillMenuLine([scriptblock]$ReadLine, [string]$Prompt) {
    Write-Host "$Prompt " -NoNewline
    $answer = & $ReadLine
    if ($null -eq $answer -or $answer.Trim() -ieq 'q' -or ($answer.Length -eq 1 -and $answer[0] -in [char[]]@(4, 26))) {
        throw [System.OperationCanceledException]::new('Installation cancelled.')
    }
    $answer.Trim()
}

function Read-SkillMenuChoice([scriptblock]$ReadLine, [string]$Prompt, [string[]]$Options, [int]$Default, [switch]$Multiple) {
    Write-Host "`n$Prompt"
    for ($index = 0; $index -lt $Options.Count; $index++) { Write-Host "  $($index + 1)) $($Options[$index])" }
    $hint = if ($Multiple) { 'Enter numbers separated by commas' } else { 'Enter a number' }
    if ($Default) { $hint += " [$Default]" }
    while ($true) {
        $answer = Read-SkillMenuLine $ReadLine ($hint + ' (q to cancel)')
        if (-not $answer -and $Default) { $answer = [string]$Default }
        $numbers = @($answer -split '\s*,\s*')
        if (($Multiple -or $numbers.Count -eq 1) -and -not ($numbers | Where-Object {
            $number = 0
            -not [int]::TryParse($_, [ref]$number) -or $number -lt 1 -or $number -gt $Options.Count
        })) {
            foreach ($number in ($numbers | ForEach-Object { [int]$_ } | Select-Object -Unique)) { $Options[$number - 1] }
            return
        }
        Write-Host 'Choose a number from the list.'
    }
}

function Read-SkillMenuCatalog([scriptblock]$ReadLine, [System.Collections.IDictionary]$Skills, [string[]]$Selected) {
    $names = @($Skills.Keys)
    $query = ''
    while ($true) {
        Write-Host "`nSelect skills to install"
        $visible = @{}
        for ($index = 0; $index -lt $names.Count; $index++) {
            $skill = $Skills[$names[$index]]
            if (-not ($skill.Name.Contains($query, [StringComparison]::OrdinalIgnoreCase) -or
                      $skill.DisplayName.Contains($query, [StringComparison]::OrdinalIgnoreCase) -or
                      $skill.Description.Contains($query, [StringComparison]::OrdinalIgnoreCase))) { continue }
            $visible[$index + 1] = $skill.Name
            $mark = if ($skill.Name -in $Selected) { 'x' } else { ' ' }
            $label = if ($skill.DisplayName -eq $skill.Name) { $skill.Name } else { "$($skill.DisplayName) [$($skill.Name)]" }
            if ($skill.PluginVersion) { $label += " v$($skill.PluginVersion)" }
            Write-Host "  $($index + 1)) [$mark] $label"
            if ($skill.Description) { Write-Host "         $($skill.Description)" }
        }
        if ($query) { Write-Host "Filter: $query" }
        if (-not $visible.Count) { Write-Host 'No skills match that filter.' }
        $hidden = @($Selected | Where-Object { $_ -notin $visible.Values }).Count
        $summary = "$($Selected.Count) selected"
        if ($hidden) { $summary += " ($hidden hidden by filter)" }
        if ($Selected.Count) { $summary += ": $($Selected -join ', ')" }
        Write-Host $summary
        $answer = Read-SkillMenuLine $ReadLine 'Toggle numbers separated by commas, /text to filter by title, ID, or description, / to clear, Enter to continue (q to cancel)'
        if ($answer.StartsWith('/')) { $query = $answer.Substring(1).Trim(); continue }
        if (-not $answer) {
            if ($Selected.Count) { return $Selected }
            Write-Host 'Select at least one skill to continue.'
            continue
        }
        $numbers = @($answer -split '\s*,\s*')
        if ($numbers | Where-Object {
            $number = 0
            -not [int]::TryParse($_, [ref]$number) -or -not $visible.ContainsKey($number)
        }) {
            Write-Host 'Choose a number from the visible list.'
            continue
        }
        foreach ($number in ($numbers | ForEach-Object { [int]$_ } | Select-Object -Unique)) {
            $name = $visible[$number]
            if ($name -in $Selected) { $Selected = @($Selected | Where-Object { $_ -ne $name }) }
            else { $Selected += $name }
        }
    }
}

function Resolve-SkillMenuPath([string]$Path, [string]$Type) {
    if (-not $Path) { return }
    try {
        $resolved = Resolve-Path -LiteralPath $Path -ErrorAction Stop
        if ($resolved.Provider.Name -eq 'FileSystem' -and (Test-Path -LiteralPath $resolved.ProviderPath -PathType $Type)) {
            ConvertTo-AgentFullPath $resolved.ProviderPath
        }
    } catch { Write-Host $_.Exception.Message }
}

function Read-SkillMenuFolder([scriptblock]$ReadLine, [string]$Prompt, [switch]$UnityProject) {
    while ($true) {
        $answer = Read-SkillMenuLine $ReadLine "$Prompt (q to cancel)"
        $folder = Resolve-SkillMenuPath $answer 'Container'
        if ($folder) {
            if (-not $UnityProject -or -not (@('Assets', 'Packages', 'ProjectSettings') | Where-Object {
                -not (Test-Path -LiteralPath (Join-Path $folder $_) -PathType Container)
            })) { return $folder }
        }
        if ($UnityProject) { Write-Host 'Enter a Unity project folder containing Assets, Packages, and ProjectSettings.' }
        else { Write-Host 'Enter an existing folder.' }
    }
}

function Get-SkillMenuOperationReview($Operation) {
    $files = @(Get-AgentFilePlan -Source $Operation.Source -Destination $Operation.Destination -MetadataPath $Operation.Metadata `
        -VisibleSourceOnly -TopLevelCSharp:($Operation.Kind -eq 'exporter'))
    $metadataHash = Get-AgentHash $Operation.Metadata
    if ($metadataHash -eq 'directory') { throw "A directory blocks installation metadata at $($Operation.Metadata)" }
    if ($Operation.Kind -eq 'exporter') { $files = @($files | Where-Object source) }
    $blocked = @($files | Where-Object state -eq 'blocked')
    if ($blocked.Count) { throw "A directory blocks installation at $($blocked[0].path)" }
    [pscustomobject]@{
        Files = $files
        Conflicts = @($files | Where-Object state -eq 'conflict')
        Stamp = [ordered]@{
            files = $files
            metadata = $metadataHash
            dependencies = @($Operation.DependencyFiles | ForEach-Object { Get-AgentHash $_ })
        } | ConvertTo-Json -Depth 6 -Compress
    }
}

function Invoke-SkillMenuScript([string]$Path, [hashtable]$Parameters, [switch]$Preview) {
    $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $Path)
    foreach ($entry in $Parameters.GetEnumerator()) {
        if ($entry.Value -is [bool] -and -not $entry.Value) { continue }
        $arguments += "-$($entry.Key)"
        if ($entry.Value -isnot [bool]) { $arguments += $entry.Value }
    }
    $shell = Get-AgentPowerShellPath
    $PSNativeCommandUseErrorActionPreference = $false
    if ($Preview) {
        # ShouldProcess writes directly to the host, so capture the preview in a child shell.
        $output = & $shell @arguments -WhatIf 2>&1
        if ($LASTEXITCODE) { throw "Preflight failed: $($output -join [Environment]::NewLine)" }
        return
    }
    & $shell @arguments
    if ($LASTEXITCODE) { throw "Installer exited with code $LASTEXITCODE." }
}

function Read-SkillMenuUnity([scriptblock]$ReadLine, [string]$Source, [string]$StandardCliPath) {
    $setup = @{ CliPath = $null; CliOperation = $null; Exporter = $null }
    $dependencyPath = Join-Path $Source 'references/unity-cli-dependency.json'
    if (-not (Test-Path -LiteralPath $dependencyPath -PathType Leaf)) { return $setup }
    Import-Module (Join-Path $Source 'scripts/unity-setup.psm1') -DisableNameChecking
    Import-Module (Join-Path $Source 'scripts/unity-pipeline-install.psm1') -DisableNameChecking
    $targetVersion = (Get-Content -Raw -LiteralPath $dependencyPath | ConvertFrom-Json).requiredVersion
    $cli = Get-SceneSetupCli -IncludeStandardInstallation
    if ($cli.path) { Write-Host "`nUnity CLI $($cli.version) at $($cli.path) [$($cli.state)]" }
    else { Write-Host "`n$($cli.message)" }
    $cliOptions = @('Keep the current configuration', 'Use an existing executable')
    if ($StandardCliPath) { $cliOptions += "Install Unity CLI $targetVersion in the user profile" }
    $cliChoice = Read-SkillMenuChoice $ReadLine 'Unity CLI' $cliOptions 1
    if ($cliChoice -eq $cliOptions[1]) {
        while ($true) {
            $answer = Read-SkillMenuLine $ReadLine 'Unity CLI executable path (q to cancel)'
            $candidate = Resolve-SkillMenuPath $answer 'Leaf'
            if ($candidate) {
                $cli = Get-SceneSetupCli -UnityCliPath $candidate
                if ($cli.classification -in @('tested', 'newerUntested') -and $cli.state -ne 'undetectable') { break }
                Write-Host $cli.message
            } else { Write-Host 'Enter an existing executable file.' }
        }
    }
    $compatible = $cli.classification -in @('tested', 'newerUntested') -and $cli.state -ne 'undetectable'
    $setup.CliPath = $cli.path
    if ($cliOptions.Count -eq 3 -and $cliChoice -eq $cliOptions[2]) {
        $standardHash = Get-AgentHash $StandardCliPath
        if ($standardHash -eq 'directory') { throw "A directory blocks Unity CLI installation at $StandardCliPath" }
        if ($cli.version -eq $targetVersion -and $compatible) {
            Write-Host "Keeping Unity CLI $targetVersion at $($cli.path)."
        } elseif (-not $standardHash -or (Read-SkillMenuChoice $ReadLine "Replace the existing Unity CLI at $StandardCliPath?" @('Keep existing CLI', 'Approve CLI replacement') 1) -eq 'Approve CLI replacement') {
            $setup.CliOperation = @{
                Kind = 'cli'; Label = "Unity CLI $targetVersion -> $StandardCliPath"; Destination = $StandardCliPath
                Hash = $standardHash; Contract = $dependencyPath; ContractHash = Get-AgentHash $dependencyPath
                CliModule = Join-Path $Source 'scripts/unity-setup.psm1'
            }
        }
    }

    if ((Read-SkillMenuChoice $ReadLine 'Unity project setup' @('Install skill only', 'Install the live Editor exporter') 1) -eq 'Install skill only') { return $setup }
    $project = Read-SkillMenuFolder $ReadLine 'Unity project folder' -UnityProject
    $parameters = @{ UnityProjectRoot = $project }
    $packageFiles = @()
    if ($compatible -or $setup.CliOperation) {
        $packageFiles = @('Packages/manifest.json', 'Packages/packages-lock.json', 'ProjectSettings/ProjectVersion.txt' | ForEach-Object {
            Assert-AgentPathWithinRoot -Root $project -Path (Join-Path $project $_)
        })
        $packageHashes = @($packageFiles | ForEach-Object { Get-AgentHash $_ })
        $pipeline = Get-SceneSetupPipeline -Project $project
        if ($pipeline.state -in @('incompatible', 'undetectable')) { Write-Host $pipeline.message }
        else {
            $options = if ($pipeline.version) { @("Keep Pipeline ($($pipeline.version))", 'Approve Pipeline replacement') }
                else { @('Skip Pipeline', 'Install Pipeline') }
            if ((Read-SkillMenuChoice $ReadLine 'Unity Pipeline' $options 1) -eq $options[1]) {
                $parameters.InstallUnityPipeline = $true
                if ($pipeline.version) { $parameters.ReplaceUnityPipeline = $true }
                while ($true) {
                    $version = Read-SkillMenuLine $ReadLine 'Exact Pipeline version [Enter for latest] (q to cancel)'
                    try { Assert-ScenePipelineArguments $true ([bool]$pipeline.version) $version ([bool]$version); break }
                    catch { Write-Host $_.Exception.Message }
                }
                if ($version) { $parameters.UnityPipelineVersion = $version }
                if ((ConvertTo-Json -InputObject @($packageFiles | ForEach-Object { Get-AgentHash $_ }) -Compress) -cne
                    (ConvertTo-Json -InputObject $packageHashes -Compress)) { throw 'Unity package files changed during review. Edit selections and review the project again.' }
            }
        }
    } else { Write-Host 'Unity Pipeline requires a compatible Unity CLI. Exporter setup is still available.' }
    $destination = Join-Path $project 'Assets/Editor/AgentContext'
    $setup.Exporter = @{
        Kind = 'exporter'; Label = "Unity exporter -> $destination"; Destination = $destination
        Source = Join-Path $Source 'assets/unity/Editor/AgentContext'
        Metadata = Join-Path $project 'Library/AgentContext/.agent-project-installation.json'
        Path = Join-Path $Source 'scripts/install-project.ps1'; Parameters = $parameters
        DependencyFiles = if ($parameters.InstallUnityPipeline) { $packageFiles }
        DependencyHashes = if ($parameters.InstallUnityPipeline) { $packageHashes }
    }
    $setup
}

function Show-SkillInstallationMenu {
    param([string]$InstallerPath, [string]$RepositoryRoot, [scriptblock]$ReadLine,
        [string]$StandardCliPath = $(if ($IsWindows -and $env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'Unity/bin/unity.exe' }))

    $providers = @('Codex', 'Claude', 'Gemini', 'Copilot', 'Cursor', 'OpenCode', 'Agents')
    $skills = [ordered]@{}
    foreach ($skill in (Get-AgentInstallableSkill $RepositoryRoot | Sort-Object DisplayName, Name)) { $skills[$skill.Name] = $skill }
    if (-not $skills.Count) { throw 'No installable skills were found in this checkout.' }

    $selected = @()
    try {
        while ($true) {
            $operations = [Collections.Generic.List[hashtable]]::new()
            $unity = $null
            $selected = @(Read-SkillMenuCatalog $ReadLine $skills $selected)
            foreach ($name in $selected) {
                $clients = @(Read-SkillMenuChoice $ReadLine "Select clients for $name" $providers -Multiple)
                $default = if ($name -in @('unity-scene-context', 'windows-wizard-ux')) { 2 } else { 1 }
                $scope = Read-SkillMenuChoice $ReadLine "Installation scope for $name" @('User', 'Workspace') $default
                $workspace = if ($scope -eq 'Workspace') { Read-SkillMenuFolder $ReadLine 'Workspace folder' }
                $destinations = [Collections.Hashtable]::new((Get-AgentPathComparer))
                foreach ($client in $clients) {
                    $destination = Get-AgentSkillDestination -Name $name -Provider $client -Scope $scope -Workspace $workspace
                    if ($destinations.ContainsKey($destination)) {
                        $destinations[$destination].Clients += $client
                        continue
                    }
                    $parameters = @{ Name = $name; Provider = $client; Scope = $scope }
                    if ($workspace) { $parameters.RepoRoot = $workspace }
                    $operation = @{
                        Kind = 'skill'; Clients = @($client)
                        Destination = $destination; Source = $skills[$name].Source
                        Metadata = Join-Path $destination '.agent-skill-installation.json'
                        Path = $InstallerPath; Parameters = $parameters
                    }
                    $destinations[$destination] = $operation
                    $operations.Add($operation)
                }
                foreach ($operation in $destinations.Values) {
                    $operation.Label = "$name ($scope) -> $($operation.Destination) [$($operation.Clients -join ', ')]"
                }
                if ($name -eq 'unity-scene-context') { $unity = Read-SkillMenuUnity $ReadLine $skills[$name].Source $StandardCliPath }
            }
            if ($unity.CliOperation) { $operations.Insert(0, $unity.CliOperation) }
            if ($unity.Exporter) { $operations.Add($unity.Exporter) }

            Write-Host "`nReview installation"
            Write-Host "  Selected skills: $($selected -join ', ')"
            if ($unity.CliPath -and -not $unity.CliOperation) { Write-Host "  Use existing Unity CLI: $($unity.CliPath)" }
            $ready = $true
            foreach ($operation in $operations) {
                Write-Host "  $($operation.Label)"
                if ($operation.Kind -eq 'cli') {
                    if ((Get-AgentHash $operation.Destination) -cne $operation.Hash) {
                        Write-Warning 'The CLI executable changed during review.'
                        $ready = $false
                    }
                    continue
                }
                try {
                    if ($operation.DependencyFiles -and (ConvertTo-Json -InputObject @($operation.DependencyFiles | ForEach-Object { Get-AgentHash $_ }) -Compress) -cne
                        (ConvertTo-Json -InputObject $operation.DependencyHashes -Compress)) { throw 'Unity package files changed during review.' }
                    if ($operation.Parameters.InstallUnityPipeline) {
                        $action = if ($operation.Parameters.ReplaceUnityPipeline) { 'Replace' } else { 'Install' }
                        $version = if ($operation.Parameters.UnityPipelineVersion) { $operation.Parameters.UnityPipelineVersion } else { 'latest' }
                        Write-Host "    $action Unity Pipeline ($version). This changes Packages/manifest.json and may update the unity-pipeline skill if the CLI lacks --no-skill."
                    }
                    $review = Get-SkillMenuOperationReview $operation
                    $operation.Review = $review.Stamp
                    $new = @($review.Files | Where-Object state -eq 'new').Count
                    $same = @($review.Files | Where-Object state -eq 'same').Count
                    Write-Host "    Files: $new to add, $same already match."
                    foreach ($file in ($review.Files | Where-Object state -eq 'obsolete')) {
                        Write-Host "    Remove obsolete managed file $($file.path)"
                    }
                    if ($review.Conflicts.Count) {
                        foreach ($file in $review.Conflicts) {
                            $action = if ($file.source) { 'Replace' } else { 'Remove obsolete managed file' }
                            Write-Host "    $action $($file.path)"
                        }
                        if ((Read-SkillMenuChoice $ReadLine 'Approve the listed changes for this destination?' @('Keep existing files', 'Approve listed changes') 1) -ne 'Approve listed changes') {
                            $ready = $false
                            continue
                        }
                        $operation.Parameters.Force = $true
                    }
                    if ($operation.Parameters.RepoRoot) {
                        $exclude = Get-AgentGitExclude $operation.Parameters.RepoRoot
                        if ($exclude) { Write-Host "    Local Git exclusions may be updated in $exclude" }
                    }
                    Invoke-SkillMenuScript $operation.Path $operation.Parameters -Preview
                } catch [System.OperationCanceledException] { throw }
                catch { Write-Warning $_.Exception.Message; $ready = $false }
            }
            $options = if ($ready) { @('Install', 'Edit selections', 'Cancel') } else { @('Edit selections', 'Cancel') }
            $decision = Read-SkillMenuChoice $ReadLine 'Proceed with this batch?' $options $options.Count
            if ($decision -eq 'Cancel') { throw [System.OperationCanceledException]::new('Installation cancelled.') }
            if ($decision -eq 'Install') { break }
        }
    } catch [System.OperationCanceledException] { Write-Host $_.Exception.Message; return }

    $cliPath = $unity.CliPath
    for ($index = 0; $index -lt $operations.Count; $index++) {
        $operation = $operations[$index]
        try {
            if ($operation.Kind -eq 'cli') {
                if ((Get-AgentHash $operation.Destination) -cne $operation.Hash -or (Get-AgentHash $operation.Contract) -cne $operation.ContractHash) {
                    throw 'The CLI executable or dependency contract changed after review.'
                }
                Import-Module $operation.CliModule -DisableNameChecking
                $cliPath = Install-SceneSetupCli
            } else {
                if ((Get-SkillMenuOperationReview $operation).Stamp -cne $operation.Review) { throw 'Installation files changed after review.' }
                if ($cliPath -and ($operation.Kind -eq 'exporter' -or $operation.Parameters.Name -eq 'unity-scene-context')) {
                    $operation.Parameters.UnityCliPath = $cliPath
                }
                Invoke-SkillMenuScript $operation.Path $operation.Parameters
            }
            Write-Host "Completed $($operation.Label)"
        } catch {
            for ($pending = $index + 1; $pending -lt $operations.Count; $pending++) { Write-Host "Pending $($operations[$pending].Label)" }
            throw "Failed $($operation.Label): $($_.Exception.Message)"
        }
    }
    Write-Host 'Start a new client session to load the installed skills.'
}
