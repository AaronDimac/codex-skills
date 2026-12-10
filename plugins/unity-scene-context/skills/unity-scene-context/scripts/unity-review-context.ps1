#requires -Version 7.6
#requires -PSEdition Core

function New-ReviewCli {
    param($Context, [string]$UnityCliPath)
    New-SceneCliState $Context.Project $UnityCliPath
}

function Invoke-SceneReviewCli {
    param($Context, $Cli, [string]$Operation, [string[]]$Arguments)

    if (-not (Test-SceneCliOperation $Cli $Operation $Context.Project)) { throw 'CLI operation unavailable' }
    $command = (Get-SceneCliContract).operations.$Operation.command
    $run = Invoke-SceneCliProcess $Cli.Path (@($command) + $Arguments + @('--format','json','--non-interactive')) $Context.Project -TimeoutMilliseconds 30000
    Read-SceneCliEnvelope $run $Cli $Operation
}

function Test-ReviewAssetPath {
    param($Path)
    $Path -is [string] -and $Path -cmatch '^(Assets|Packages)/[^/]' -and $Path -notmatch '[\\:\x00-\x1f]|//|(?:^|/)\.{1,2}(?:/|$)|/$'
}

function Get-MetaGuid {
    param([string]$Text)
    $declarations = [regex]::Matches($Text.TrimStart([char]0xfeff), '(?m)^guid:[ \t]*([0-9a-fA-F]{32})[ \t]*\r?$')
    if ($declarations.Count -eq 1) { $declarations[0].Groups[1].Value.ToLowerInvariant() }
}

function Find-SelectedReferenceGuids {
    param($Value)
    if ($Value -is [Collections.IDictionary]) {
        if ($Value.state -eq 'reference' -and $Value.resolution -eq 'external' -and $Value.guid -match '^[0-9a-fA-F]{32}$') {
            $Value.guid.ToLowerInvariant()
        } else {
            foreach ($child in $Value.Values) { Find-SelectedReferenceGuids $child }
        }
    } elseif ($Value -is [array]) {
        foreach ($child in $Value) { Find-SelectedReferenceGuids $child }
    }
}

function Find-ReviewMetaPaths {
    param($Context, [string]$Source, [string]$Revision, [string[]]$Guids)

    # Large or unreadable scans cannot establish uniqueness or absence.
    $matchesByGuid = @{}
    foreach ($guid in $Guids) { $matchesByGuid[$guid] = [Collections.Generic.List[string]]::new() }
    $complete = $true
    $limit = 4096
    try {
        if ($Source -eq 'Worktree') {
            $options = [IO.EnumerationOptions]::new()
            $options.RecurseSubdirectories = $true
            $options.AttributesToSkip = [IO.FileAttributes]::ReparsePoint
            $options.IgnoreInaccessible = $false
            $count = $bytes = 0
            foreach ($folder in @('Assets','Packages')) {
                $root = Assert-AgentPathWithinRoot -Root $Context.Project -Path (Join-Path $Context.Project $folder)
                foreach ($file in [IO.Directory]::EnumerateFiles($root, '*.meta', $options)) {
                    $length = [IO.FileInfo]::new($file).Length
                    $count++
                    $bytes += $length
                    if ($count -gt $limit -or $bytes -gt 8MB) { throw 'Metadata scan budget exhausted' }
                    if ($length -gt 65536) { $complete = $false; continue }
                    $guid = Get-MetaGuid ([IO.File]::ReadAllText($file))
                    if (-not $guid) { $complete = $false; continue }
                    $path = [IO.Path]::GetRelativePath($Context.Project, $file).Replace('\','/')
                    if ($guid -and $matchesByGuid.ContainsKey($guid) -and (Test-ReviewAssetPath $path)) {
                        $matchesByGuid[$guid].Add($path.Substring(0, $path.Length - 5))
                    }
                }
            }
        } elseif ($Source -ne 'Revision' -or $Revision) {
            $paths = @(($Context.Prefix + 'Assets'), ($Context.Prefix + 'Packages'))
            $arguments = if ($Source -eq 'Index') {
                @('ls-files','--stage','--full-name','-z','--','Assets','Packages')
            } else { @('ls-tree','--full-tree','-r','-z',$Revision,'--') + $paths }
            $listing = Invoke-ContextGit $Context $arguments -MaxBytes 8MB
            $entries = @(foreach ($record in $listing.Text.Split([char]0, [StringSplitOptions]::RemoveEmptyEntries)) {
                if ($record -notmatch '^([^\t]+)\t(.+\.meta)$') { continue }
                $header, $path = $Matches[1], $Matches[2]
                if (-not $path.StartsWith($Context.Prefix, [StringComparison]::Ordinal)) { continue }
                $path = $path.Substring($Context.Prefix.Length)
                if (-not (Test-ReviewAssetPath $path)) { continue }
                if ($header -notmatch '^(?:100644|100755) (?:blob )?([0-9a-f]{40}|[0-9a-f]{64})(?: (0))?$') { $complete = $false; continue }
                [pscustomobject]@{ sha=$Matches[1]; path=$path.Substring(0, $path.Length - 5) }
            })
            if ($entries.Count -gt $limit) { $entries = @($entries | Select-Object -First $limit); $complete = $false }
            if ($entries.Count) {
                # Git queues reads until flush so the parent can finish writing stdin first.
                $requests = [Text.Encoding]::ASCII.GetBytes('contents ' + ($entries.sha -join "`ncontents ") + "`nflush`n")
                $batch = (Invoke-ContextGit $Context @('cat-file','--batch-command','--buffer') -InputBytes $requests -MaxBytes 8MB).Bytes
                $offset = 0
                foreach ($entry in $entries) {
                    $end = [Array]::IndexOf($batch, [byte]10, $offset)
                    if ($end -lt $offset) { throw 'Incomplete Git metadata response' }
                    $header = [Text.Encoding]::ASCII.GetString($batch, $offset, $end - $offset)
                    if ($header -notmatch '^([0-9a-f]+) blob ([0-9]+)$' -or $Matches[1] -cne $entry.sha) { throw 'Unexpected Git metadata response' }
                    $length = [int]$Matches[2]
                    $offset = $end + 1
                    if ($offset + $length -ge $batch.Length -or $batch[$offset + $length] -ne 10) { throw 'Incomplete Git metadata blob' }
                    if ($length -le 65536) {
                        $guid = Get-MetaGuid ([Text.Encoding]::UTF8.GetString($batch, $offset, $length))
                        if (-not $guid) { $complete = $false }
                        if ($guid -and $matchesByGuid.ContainsKey($guid)) { $matchesByGuid[$guid].Add($entry.path) }
                    } else { $complete = $false }
                    $offset += $length + 1
                }
            }
        }
    } catch { $complete = $false }

    foreach ($guid in $Guids) {
        $paths = $matchesByGuid[$guid]
        $status = if ($paths.Count -gt 1) { 'ambiguous' } elseif (-not $complete) { 'unknown' } elseif ($paths.Count) { 'resolved' } else { 'notFound' }
        $item = [ordered]@{guid=$guid; status=$status}
        if ($status -eq 'resolved') { $item.path = $paths[0] }
        $item
    }
}

function Get-ReviewReferenceTargets {
    param($Context, $Cli, $Values, $Identity, [string]$Side, [int]$Limit=50)
    $guids = @(Find-SelectedReferenceGuids $Values | Sort-Object -Unique)
    $selected = @($guids | Select-Object -First $Limit)
    if (-not $selected.Count) { return [ordered]@{items=@();omitted=$guids.Count} }
    $cliTargets = @{}
    $source = $Identity.kind
    $revision = $Identity.revision
    if ($Context.Repo -and ($source -eq 'worktree' -or ($source -eq 'revision' -and $revision))) {
        try {
            $arguments = $selected
            if ($source -eq 'revision') { $arguments += @('--at', $revision) }
            $data = Invoke-SceneReviewCli $Context $Cli 'guid' $arguments
            if ($data.items -isnot [array] -or $data.partial -isnot [bool] -or $data.partial -or $data.nextPage -or $data.total -ne $selected.Count) {
                throw 'Incomplete CLI reference lookup'
            }
            foreach ($guid in $selected) {
                $items = @($data.items | Where-Object { $_.guid -is [string] -and $_.guid -eq $guid })
                if ($items.Count -gt 1) { $cliTargets[$guid] = [ordered]@{status='ambiguous'}; continue }
                if ($items.Count -ne 1) { continue }
                $item = $items[0]
                $path = $item.resolvedPath
                if ($path -is [string] -and $Context.Prefix -and $path.StartsWith($Context.Prefix, [StringComparison]::Ordinal)) {
                    $path = $path.Substring($Context.Prefix.Length)
                }
                if ($item.status -ceq 'present' -and (Test-ReviewAssetPath $path)) {
                    $cliTargets[$guid] = [ordered]@{status='resolved';path=$path}
                } elseif ($item.status -ceq 'built-in') {
                    $cliTargets[$guid] = [ordered]@{status='builtIn'}
                } elseif ($item.status -ceq 'package') {
                    $cliTargets[$guid] = [ordered]@{status='package'}
                }
            }
        } catch { }
    }
    # Unity can return the first duplicate GUID. Only a source-scoped metadata scan can confirm uniqueness.
    $items = @(foreach ($target in (Find-ReviewMetaPaths $Context $source $revision $selected)) {
        $advisory = $cliTargets[$target.guid]
        if ($advisory.status -eq 'ambiguous') {
            $target.status = 'ambiguous'
            $target.Remove('path')
        } elseif ($target.status -eq 'resolved' -and $advisory.status -eq 'resolved' -and $advisory.path -ceq $target.path) {
            $target.path = $advisory.path
        } elseif ($target.status -eq 'notFound' -and $advisory.status -in @('builtIn','package')) {
            $target.status = $advisory.status
        }
        $target.side = $Side
        $target
    })
    [ordered]@{ items=$items; omitted=$guids.Count - $selected.Count }
}

function Get-BranchReview {
    param($Context, $Cli, $Files, [string]$Since, [string]$Base, [string]$To)
    $review = [ordered]@{status='unavailable';items=@();omittedItems=0}
    $facts = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    try {
        $data = Invoke-SceneReviewCli $Context $Cli 'summarize' @('--since',$Since,'--to',$To,'--objects')
        if ($data.base -cne $Base -or $data.since -cne $Since -or $data.to -cne $To -or $data.changes -isnot [array] -or $data.risks -isnot [array]) {
            throw 'Unexpected CLI branch summary'
        }
        $known = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($file in $Files) { [void]$known.Add($file.path) }
        $partial = $false
        foreach ($change in $data.changes) {
            if ($change.path -isnot [string] -or -not $change.path.StartsWith($Context.Prefix, [StringComparison]::Ordinal)) { continue }
            $path = $change.path.Substring($Context.Prefix.Length)
            if (-not $known.Contains($path)) { continue }
            $reasons = [Collections.Generic.List[string]]::new()
            if ($null -ne $change.objects) {
                $objects = $change.objects
                if ($objects.from -cne $Base -or $objects.to -cne $To -or $objects.path -cne $change.path -or $objects.changes -isnot [array]) {
                    throw 'Unexpected CLI object summary'
                }
                $partial = $partial -or $objects.valuesTruncated -eq $true -or $objects.referencesTruncated -eq $true
                foreach ($entry in $objects.changes) {
                    if ($entry.changedFields -isnot [array] -or @($entry.changedFields | Where-Object { $_ -isnot [string] }).Count) { throw 'Unexpected CLI changed fields' }
                    if ($null -ne $entry.values -and $entry.values -isnot [array]) { throw 'Unexpected CLI object values' }
                    $event = $entry.changedFields -match '(?:^|\.)m_PersistentCalls(?:\.|$)'
                    foreach ($value in $entry.values) {
                        if ($value.truncated -is [bool] -and $value.truncated) { $partial = $true }
                        if (($value.fromReferences -is [array] -and $value.fromReferences.Count) -or ($value.toReferences -is [array] -and $value.toReferences.Count)) {
                            if (-not $reasons.Contains('reference')) { $reasons.Add('reference') }
                        }
                        # The CLI may present a whole event as one changed field.
                        if (@($value.from,$value.to) -match '(?:\bm_PersistentCalls:|\bm_Target:.*\bm_MethodName:)') { $event = $true }
                    }
                    if ($event -and -not $reasons.Contains('unityEvent')) { $reasons.Add('unityEvent') }
                    if ($entry.prefabInstance -is [bool] -and $entry.prefabInstance -and -not $reasons.Contains('prefabOverride')) { $reasons.Add('prefabOverride') }
                }
            }
            if (($path.EndsWith('.meta', [StringComparison]::Ordinal) -and $change.change -in @('added','deleted','renamed')) -or
                @($data.risks | Where-Object { $_.path -ceq $change.path }).Count) { $reasons.Add('metaRisk') }
            if ($reasons.Count) {
                if ($facts.ContainsKey($path)) { throw 'Duplicate CLI branch path' }
                $facts[$path] = $reasons.ToArray()
            }
        }
        $review.status = if ($partial) { 'partial' } else { 'available' }
    } catch {
        $facts.Clear()
        $review.reason = 'CLI branch evidence was unavailable or incompatible.'
    }
    [ordered]@{ result=$review; reasons=$facts }
}

function Test-AffectedProject {
    param($Context, $Path)
    if ($Path -isnot [string]) { return $false }
    $expected = $Context.Project.Replace('\','/').TrimEnd('/')
    $actual = $Path.Replace('\','/').TrimEnd('/')
    # Unity redacts the account segment in machine output on some platforms.
    $redacted = $expected -replace '^(?i:([a-z]:/Users/|/(?:home|Users)/))[^/]+(?=/)', '$1<user>'
    $comparison = Get-AgentPathComparison
    $actual.Equals($expected, $comparison) -or $actual.Equals($redacted, $comparison)
}

function Get-SceneAffected {
    param($Context, $Cli, [string]$Source, [string]$Base, [string]$To, [string]$ReviewSince, [bool]$ExplicitWorktree, [int]$MaxPaths)
    $result = [ordered]@{status='unavailable';lowerBound=$true;paths=@();omittedPaths=0}
    try {
        $head = Resolve-ContextRevision $Context 'HEAD' -AllowUnborn
        if (-not $head) { $result.reason='Impact needs a committed HEAD.'; return $result }
        if ($ExplicitWorktree -and $Source -eq 'Worktree' -and $Base -ceq $head) {
            $since = $head
            $result.source = 'worktree'
        } elseif ($ReviewSince -and $To -ceq $head) {
            $since = $ReviewSince
            $result.source = 'head'
            if ((Invoke-ContextGit $Context @('status','--porcelain','-z','--untracked-files=all','--','.')).Text) {
                $result.reason='Branch impact requires a clean project.'
                return $result
            }
        } else {
            $result.reason='Impact requires explicit Worktree against HEAD or a branch review ending at HEAD.'
            return $result
        }
        $data = Invoke-SceneReviewCli $Context $Cli 'affected' @('--project-path',$Context.Project,'--since',$since)
        if (-not (Test-AffectedProject $Context $data.project) -or $data.since -cne $since -or $data.base -cne $Base -or
            $data.lowerBound -isnot [bool] -or -not $data.lowerBound -or $data.affected -isnot [array] -or $data.changed -isnot [array] -or
            $data.assemblies -isnot [array] -or $data.testAssemblies -isnot [array] -or $data.holes.truncated -isnot [bool]) {
            throw 'Unexpected CLI impact response'
        }
        if ((Resolve-ContextRevision $Context 'HEAD') -cne $head -or
            ($result.source -eq 'head' -and (Invoke-ContextGit $Context @('status','--porcelain','-z','--untracked-files=all','--','.')).Text)) {
            $result.reason='Project source changed during impact analysis.'
            return $result
        }
        $holes = [ordered]@{truncated=$data.holes.truncated}
        foreach ($key in @('binaryAssets','unreadableAssets','changedWithoutGuid','unreadableAssemblies','unreadableMetaFiles')) {
            $value = $data.holes.$key
            if (($value -isnot [int] -and $value -isnot [long]) -or $value -lt 0) { throw 'Unexpected CLI impact scan gaps' }
            $holes[$key] = $value
        }
        $paths = @(foreach ($item in $data.affected) {
            if (-not (Test-ReviewAssetPath $item.path)) { throw 'Unexpected CLI impacted asset path' }
            if ([IO.Path]::GetExtension($item.path) -in @('.unity','.prefab')) { $item.path }
        })
        $paths = @($paths | Sort-Object -CaseSensitive -Unique)
        $result.status = 'available'
        $result.counts = [ordered]@{scenes=@($paths -like '*.unity').Count;prefabs=@($paths -like '*.prefab').Count;changed=$data.changed.Count;assemblies=$data.assemblies.Count;testAssemblies=$data.testAssemblies.Count}
        $result.holes = $holes
        $result.paths = @($paths | Select-Object -First $MaxPaths)
        $result.omittedPaths = $paths.Count - $result.paths.Count
    } catch { $result.reason='CLI static impact was unavailable or incompatible.' }
    return $result
}
