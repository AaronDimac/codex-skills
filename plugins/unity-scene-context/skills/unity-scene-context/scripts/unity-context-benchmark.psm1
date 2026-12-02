#requires -Version 7.6
#requires -PSEdition Core
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'unity-serialized-context.psm1') -DisableNameChecking

function Write-BenchmarkJson($Path, $Value) {
    [IO.File]::WriteAllText($Path, (ConvertTo-Json -InputObject $Value -Depth 90), [Text.UTF8Encoding]::new($false))
}

function New-BenchmarkProcess($Executable, [string[]]$Arguments, $Directory, [hashtable]$Environment = @{}) {
    $start = [Diagnostics.ProcessStartInfo]::new()
    if ([IO.Path]::GetExtension($Executable) -eq '.ps1') {
        $start.FileName = (Get-Process -Id $PID).Path
        foreach ($arg in @('-NoProfile', '-File', $Executable)) { $start.ArgumentList.Add($arg) }
    } else { $start.FileName = $Executable }
    foreach ($arg in $Arguments) { $start.ArgumentList.Add($arg) }
    $start.WorkingDirectory = $Directory
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    # Other helpers can change Console.InputEncoding; JSON-RPC must never start with a BOM.
    $start.StandardInputEncoding = [Text.UTF8Encoding]::new($false)
    $start.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
    $start.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
    foreach ($key in $Environment.Keys) {
        if ($null -eq $Environment[$key]) { [void]$start.Environment.Remove($key) }
        else { $start.Environment[$key]=[string]$Environment[$key] }
    }
    return [Diagnostics.Process]::Start($start)
}

function Stop-BenchmarkProcess($Process) {
    if ($Process) {
        if (-not $Process.HasExited) { $Process.Kill($true) }
        $Process.WaitForExit()
        $Process.Dispose()
    }
}

function Invoke-BenchmarkRpc($Process, $Method, $Params, [int]$Id) {
    $Process.StandardInput.WriteLine((@{id=$Id;method=$Method;params=$Params} | ConvertTo-Json -Depth 30 -Compress))
    $Process.StandardInput.Flush()
    $deadline = [DateTime]::UtcNow.AddSeconds(30)
    while ([DateTime]::UtcNow -lt $deadline) {
        $line = $Process.StandardOutput.ReadLineAsync()
        $remaining = [Math]::Max(1, [int]($deadline - [DateTime]::UtcNow).TotalMilliseconds)
        if (-not $line.Wait($remaining)) { throw "Codex $Method timed out" }
        if ($null -eq $line.Result) { throw "Codex exited during $Method" }
        $message = $line.Result | ConvertFrom-Json -AsHashtable
        if ($message.error -and $null -eq $message.id) { throw "Codex protocol error during ${Method}: $($message.error.code)" }
        if ($message.id -eq $Id) {
            if ($message.error) { throw "Codex $Method failed: $($message.error.message)" }
            return $message.result
        }
    }
    throw "Codex $Method timed out"
}

function Get-BenchmarkCodexState($Executable, [string]$Directory, [string[]]$Overrides = @(), [switch]$Models, [string]$DiagnosticPath, [hashtable]$Environment = @{}) {
    $process = $null
    try {
        $process = New-BenchmarkProcess $Executable (@('app-server','--disable','apps','--disable','hooks') + $Overrides) $Directory $Environment
        $stderr = $process.StandardError.ReadToEndAsync()
        $null = Invoke-BenchmarkRpc $process 'initialize' @{clientInfo=@{name='usc_benchmark';version='1.0.0'}} 1
        $process.StandardInput.WriteLine('{"method":"initialized"}')
        $config = Invoke-BenchmarkRpc $process 'config/read' @{cwd=$Directory;includeLayers=$false} 2
        $skills = Invoke-BenchmarkRpc $process 'skills/list' @{cwds=@($Directory);forceReload=$true} 3
        $modelsResult = $null
        $authenticated=$false
        if ($Models) {
            $account=Invoke-BenchmarkRpc $process 'account/read' @{refreshToken=$false} 4
            $authenticated=($null -ne $account.account -or $account.requiresOpenaiAuth -eq $false)
            if ($authenticated) { $modelsResult=Invoke-BenchmarkRpc $process 'model/list' @{limit=100} 5 }
        }
        return @{config=$config.config;skills=@($skills.data | ForEach-Object { $_.skills });models=$modelsResult.data;authenticated=$authenticated}
    } finally {
        Stop-BenchmarkProcess $process
        if ($DiagnosticPath -and $stderr) { [IO.File]::WriteAllText($DiagnosticPath,$stderr.GetAwaiter().GetResult()) }
    }
}

function Get-BenchmarkHash($Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }

function Get-BenchmarkProjectState($Root) {
    $files = [ordered]@{}
    foreach ($directory in @('Assets','Packages','ProjectSettings')) {
        foreach ($file in Get-ChildItem -LiteralPath (Join-Path $Root $directory) -File -Recurse | Sort-Object FullName) {
            if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Reparse-point project input: $($file.FullName)" }
            $relative = [IO.Path]::GetRelativePath($Root, $file.FullName).Replace('\','/')
            $files[$relative] = Get-BenchmarkHash $file.FullName
        }
    }
    $head = & git -C $Root rev-parse --verify HEAD 2>$null
    if ($LASTEXITCODE -ne 0) { throw 'Benchmark requires a Git repository with an existing HEAD.' }
    $dirty = @(& git -C $Root status --porcelain=v1 --untracked-files=all -- . ':(exclude)Library' ':(exclude)Temp' ':(exclude)Logs' ':(exclude)obj')
    if ($LASTEXITCODE -ne 0) { throw 'Cannot read Git status.' }
    return [ordered]@{head=($head -join '').Trim();dirty=$dirty;files=$files}
}

function Get-BenchmarkStateFingerprint($State) {
    $json = ConvertTo-Json -InputObject $State -Depth 10 -Compress
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($json)))
}

function Get-BenchmarkRecordText($Text, $FileID) {
    $match = [regex]::Match($Text, '(?ms)^--- !u!\d+ &' + [regex]::Escape($FileID) + '(?: stripped)?\s*\r?\n.*?(?=^--- !u!|\z)')
    if ($match.Success) { return $match.Value }
    return ''
}

function New-BenchmarkManifest($Root, [int]$Seed) {
    $candidates = @{scalar=[Collections.Generic.List[object]]::new();reference=[Collections.Generic.List[object]]::new();event=[Collections.Generic.List[object]]::new()}
    $exclusions = [Collections.Generic.List[object]]::new()
    $assets = @(Get-ChildItem -LiteralPath (Join-Path $Root 'Assets') -File -Recurse | Where-Object Extension -in @('.unity','.prefab','.asset') | Sort-Object FullName)
    foreach ($asset in $assets) {
        $relative = [IO.Path]::GetRelativePath($Root, $asset.FullName).Replace('\','/')
        if ($asset.Length -gt 67108864 -or ($asset.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            $exclusions.Add(@{assetPath=$relative;reason='Input exceeds 64 MiB or is a reparse point'}); continue
        }
        $context = New-SerializedContext $Root $relative
        $snapshot = Read-AssetSnapshot (Get-AssetSnapshot $context 'Worktree' '')
        if (-not $snapshot.Document.Complete -or $snapshot.Document.Warnings.Count) {
            $exclusions.Add(@{assetPath=$relative;reason='Unsupported, binary, ambiguous, or incomplete serialized input'}); continue
        }
        $text = [Text.Encoding]::UTF8.GetString($snapshot.Bytes).TrimStart([char]0xFEFF)
        $objectPathCounts=@{};$componentCounts=@{};$rawRecords=@{}
        foreach ($record in $snapshot.Document.Objects) {
            if ($record.Class -eq 'GameObject') { $path=(Get-RecordIdentity $record $snapshot.Document).objectPath;if ($path) { $objectPathCounts[$path]=1+[int]$objectPathCounts[$path] } }
            if ($record.Owner) { $key=$record.Owner+'|'+$record.Class;$componentCounts[$key]=1+[int]$componentCounts[$key] }
        }
        foreach ($match in [regex]::Matches($text,'(?ms)^--- !u!\d+ &(-?\d+)(?: stripped)?\s*\r?\n.*?(?=^--- !u!|\z)')) { $rawRecords[$match.Groups[1].Value]=$match.Value }
        foreach ($record in $snapshot.Document.Objects) {
            if ($record.Stripped -or -not $record.Owner -or $record.Class -in @('Transform','RectTransform')) { continue }
            $identity = Get-RecordIdentity $record $snapshot.Document
            if (-not $identity.objectPath -or $identity.relationshipWarning) { continue }
            if ($objectPathCounts[$identity.objectPath] -ne 1 -or $componentCounts[$record.Owner+'|'+$record.Class] -ne 1) { continue }
            $raw = $rawRecords[$record.FileID]
            foreach ($field in @($record.Fields.Keys | Sort-Object)) {
                $node = $record.Fields[$field]
                $kind = ''; $value = ''; $targetID = ''; $targetPath = ''; $method = ''; $fragments = @()
                if ($identity.objectPath.Contains('/') -and $field -match '^[A-Za-z_][A-Za-z_0-9]*$' -and $field -notmatch '^m_' -and $node.Kind -eq 'scalar' -and $node.Spelling -match '^(?:-?\d+(?:\.\d+)?|true|false)$') {
                    $kind='scalar'; $value=$node.Spelling
                    $fragments=@("  ${field}: $value")
                } elseif ($field -match '^[A-Za-z_][A-Za-z_0-9]*$' -and $field -notin @('m_GameObject','m_Script','m_CorrespondingSourceObject','m_PrefabInstance','m_PrefabAsset') -and $node.Map -and $node.Map.ContainsKey('fileID') -and -not $node.Map.ContainsKey('guid')) {
                    $targetID=[UnitySerialized.Reader]::Ref($node)
                    if ($targetID -eq '0' -or -not $snapshot.Document.ByID.ContainsKey($targetID)) { continue }
                    $kind='reference'; $targetPath=(Get-RecordIdentity $snapshot.Document.ByID[$targetID] $snapshot.Document).objectPath
                    $fragments=@("  ${field}: {fileID: $targetID}")
                } elseif ($field -match '^[A-Za-z_][A-Za-z_0-9]*\.m_PersistentCalls\.m_Calls\[\d+\]$' -and $node.Map -and $node.Map.ContainsKey('m_Target') -and $node.Map.ContainsKey('m_MethodName')) {
                    $target=$node.Map['m_Target']; $targetID=[UnitySerialized.Reader]::Ref($target)
                    $method=[UnitySerialized.Reader]::Text($node.Map['m_MethodName'])
                    if ($target.Map.ContainsKey('guid') -or -not $snapshot.Document.ByID.ContainsKey($targetID) -or $method -notmatch '^[A-Za-z_][A-Za-z_0-9]*$') { continue }
                    $kind='event'; $targetPath=(Get-RecordIdentity $snapshot.Document.ByID[$targetID] $snapshot.Document).objectPath
                    $fragments=@("m_Target: {fileID: $targetID}", "m_MethodName: $method")
                }
                if (-not $kind -or -not $fragments.Count -or ($kind -in @('reference','event') -and -not $targetPath)) { continue }
                # The parser proposes candidates; literal source fragments independently reject normalization surprises.
                if (@($fragments | Where-Object { -not $raw.Contains($_, [StringComparison]::Ordinal) }).Count) { continue }
                if ($candidates[$kind].Count -ge 1000) { continue }
                $task = @{id=$kind;category=$kind;assetPath=$relative;objectPath=$identity.objectPath;component=$record.Class;fieldPath=$field
                    sha256=$snapshot.Identity.sha256;expected=@{fileID=$record.FileID;value=$value;targetFileID=$targetID;targetObjectPath=$targetPath;method=$method};evidenceFragments=$fragments}
                $task.question="In saved working-tree asset '$relative', on object '$($identity.objectPath)', component '$($record.Class)', inspect serialized field '$field'. " + $(switch($kind){scalar{'Return its exact serialized scalar spelling.'}reference{'Resolve the local reference and return its target fileID and object path.'}event{'Return this listener target fileID, target object path, and method.'}})
                $candidates[$kind].Add($task)
            }
        }
    }
    $random=[Random]::new($Seed); $tasks=@(); $unavailable=@()
    foreach ($category in @('scalar','reference','event')) {
        if ($candidates[$category].Count) { $tasks += $candidates[$category][$random.Next($candidates[$category].Count)] }
        else { $unavailable += $category }
    }
    return @{benchmarkManifestVersion=1;seed=$Seed;tasks=$tasks;unavailableCategories=$unavailable;exclusions=@($exclusions);oracle='Existing serialized parser plus literal raw-record verification; not independent parser certification'}
}

function Assert-BenchmarkManifest($Manifest, $Root) {
    if ($Manifest.benchmarkManifestVersion -ne 1 -or -not @($Manifest.tasks).Count) { throw 'Unsupported or empty benchmark manifest.' }
    $ids=@{}
    foreach ($task in $Manifest.tasks) {
        if ($task.id -notmatch '^[a-zA-Z0-9_-]+$' -or $ids.ContainsKey($task.id)) { throw 'Invalid or duplicate task ID.' }
        $ids[$task.id]=$true
        $context=New-SerializedContext $Root $task.assetPath
        if ((Get-BenchmarkHash (Join-Path $Root $context.Asset)) -ine $task.sha256) { throw "Manifest source changed: $($task.assetPath)" }
        $raw=Get-BenchmarkRecordText ([IO.File]::ReadAllText((Join-Path $Root $context.Asset))) $task.expected.fileID
        if (-not $raw -or -not @($task.evidenceFragments).Count -or @($task.evidenceFragments | Where-Object { -not $raw.Contains($_, [StringComparison]::Ordinal) }).Count) { throw 'Manifest evidence does not match the source record.' }
    }
}

function New-BenchmarkOverrides($State, $SkillPath, [bool]$Enabled, $Model, $Reasoning) {
    $overrides=[Collections.Generic.List[string]]::new()
    foreach ($setting in @('features.apps=false','features.hooks=false','features.multi_agent=false','features.memories=false','features.browser_use=false','features.computer_use=false','web_search="disabled"','project_doc_max_bytes=0','approval_policy="never"')) {
        $overrides.Add('-c');$overrides.Add($setting)
    }
    foreach ($table in @('mcp_servers','plugins')) {
        foreach ($name in @($State.config[$table].Keys | Where-Object { $_ })) {
            # Codex splits override keys on dots; quoting creates a different, invalid server name.
            if ($name.Contains('.')) { throw "Cannot safely override dotted $table key '$name' with this Codex CLI protocol." }
            $overrides.Add('-c');$overrides.Add("$table.$name.enabled=false")
        }
    }
    $skills=@($State.skills | Sort-Object path -Unique | ForEach-Object {
        $path=if ([IO.Path]::GetFileName($_.path) -eq 'SKILL.md') { $_.path } else { Join-Path $_.path 'SKILL.md' }
        '{path='+($path.Replace('\','/') | ConvertTo-Json -Compress)+',enabled=false}'
    })
    # Codex 0.163 matches canonical SKILL.md paths, despite older folder-path documentation.
    $skills += '{path='+((Join-Path $SkillPath 'SKILL.md').Replace('\','/') | ConvertTo-Json -Compress)+',enabled='+$Enabled.ToString().ToLowerInvariant()+'}'
    $overrides.Add('-c');$overrides.Add('skills.config=['+($skills -join ',')+']')
    $overrides.Add('-c');$overrides.Add('model='+($Model | ConvertTo-Json -Compress))
    $overrides.Add('-c');$overrides.Add('model_reasoning_effort='+($Reasoning | ConvertTo-Json -Compress))
    return ,$overrides.ToArray()
}

function Invoke-BenchmarkWorker($Executable, [string[]]$Arguments, $Directory, $Prompt, $LogPath, $ErrorPath, [int]$TimeoutSeconds, [hashtable]$Environment = @{}) {
    $process=$null; $stdout=$null; $stderr=$null; $watch=[Diagnostics.Stopwatch]::StartNew(); $status='completed'
    try {
        $stdout=[IO.File]::Create($LogPath); $stderr=[IO.File]::Create($ErrorPath)
        $process=New-BenchmarkProcess $Executable $Arguments $Directory $Environment
        $outTask=$process.StandardOutput.BaseStream.CopyToAsync($stdout)
        $errTask=$process.StandardError.BaseStream.CopyToAsync($stderr)
        $inputTask=$process.StandardInput.WriteAsync($Prompt);$inputClosed=$false
        while (-not $process.WaitForExit(100)) {
            if (-not $inputClosed -and $inputTask.IsCompleted) { $null=$inputTask.GetAwaiter().GetResult();$process.StandardInput.Close();$inputClosed=$true }
            if ($watch.Elapsed.TotalSeconds -ge $TimeoutSeconds) { $status='timeout';break }
            if ($stdout.Length + $stderr.Length -gt 33554432) { $status='executionFailure';break }
        }
        if ($status -ne 'completed') { $process.Kill($true);$process.WaitForExit() }
        $drain=[Threading.Tasks.Task]::WhenAll([Threading.Tasks.Task[]]@($outTask,$errTask))
        if (-not $drain.Wait(2000)) { $process.StandardOutput.Close();$process.StandardError.Close();$status='executionFailure' }
        $null=$outTask.GetAwaiter().GetResult();$null=$errTask.GetAwaiter().GetResult()
        if ($status -eq 'completed' -and $process.ExitCode -ne 0) { $status='executionFailure' }
        return @{executionStatus=$status;exitCode=$process.ExitCode;elapsedMs=$watch.ElapsedMilliseconds}
    } catch [Management.Automation.PipelineStoppedException] { throw }
    catch {
        return @{executionStatus='executionFailure';exitCode=$null;elapsedMs=$watch.ElapsedMilliseconds;error=$_.Exception.Message}
    } finally {
        Stop-BenchmarkProcess $process
        if ($stdout) { $stdout.Dispose() }; if ($stderr) { $stderr.Dispose() }
    }
}

function Get-BenchmarkAuditCommand([string]$Command) {
    if ($Command -match '(?is)\A"[^"]*[/\\]pwsh\.exe"\s+-Command\s+''(?<script>[^'']*)''\s*\z') { $Command=$Matches.script }
    elseif ($Command -match '(?is)\A"[^"]*[/\\]pwsh\.exe"\s+-Command\s+"(?<script>.*)"\s*\z') {
        # Codex renders nested shell quotes in the transcript. Decode only its literal exporter exclusion.
        $displayQuote=[string][char]39+[char]34+[char]39
        $exclusion='!Assets/Editor/AgentContext/**'
        $Command=$Matches.script.Replace('\"','"').Replace($displayQuote+$exclusion+$displayQuote,"'$exclusion'")
    }
    $errorsFound=$null
    $ast=[Management.Automation.Language.Parser]::ParseInput($Command,[ref]$null,[ref]$errorsFound)
    if ($errorsFound) { return $Command }
    $excluded=@(foreach ($statement in $ast.EndBlock.Statements) {
        if ($statement -isnot [Management.Automation.Language.PipelineAst] -or $statement.PipelineElements.Count -ne 1) { continue }
        $commandAst=$statement.PipelineElements[0]
        if ($commandAst -isnot [Management.Automation.Language.CommandAst] -or $commandAst.GetCommandName() -cne 'rg') { continue }
        $elements=$commandAst.CommandElements
        for ($i=1; $i -lt $elements.Count; $i++) {
            $flag=$elements[$i].Extent.Text
            if ($flag -cin @('-n','--line-number','--hidden','--files','-l','-i','-F','--no-heading','--no-ignore','-S')) { continue }
            if (-not $flag.StartsWith('-') -and $elements[$i] -is [Management.Automation.Language.StringConstantExpressionAst]) { continue }
            if ($flag -cnotin @('--glob','-g') -or $i+1 -ge $elements.Count) { break }
            $argument=$elements[++$i]
            if ($argument -isnot [Management.Automation.Language.StringConstantExpressionAst]) { break }
            if ($argument.Value.Replace('\','/') -ceq '!Assets/Editor/AgentContext/**') { $argument.Extent }
        }
    })
    foreach ($span in ($excluded | Sort-Object StartOffset -Descending)) {
        $Command=$Command.Remove($span.StartOffset,$span.EndOffset-$span.StartOffset)
    }
    return $Command
}

function Get-BenchmarkTelemetry($LogPath, [string[]]$ForbiddenPaths, [string]$WorkspacePath, [switch]$RecognizeRgExclusions) {
    $usage=$null; $violations=[Collections.Generic.List[string]]::new();$toolCalls=0;$helperTimings=@();$failed=$false;$toolOutputBytes=0;$commands=@{};$repeatedCommands=0
    foreach ($line in [IO.File]::ReadAllLines($LogPath)) {
        try { $event=$line | ConvertFrom-Json -AsHashtable } catch { $failed=$true;continue }
        if ($event.type -eq 'turn.completed') {
            if ($event.usage -isnot [Collections.IDictionary]) { $failed=$true;continue }
            if (-not $usage) { $usage=@{input_tokens=0;cached_input_tokens=0;output_tokens=0;reasoning_output_tokens=$null} }
            foreach ($key in @('input_tokens','cached_input_tokens','output_tokens')) {
                if (-not $event.usage.ContainsKey($key) -or $event.usage[$key] -lt 0) { $failed=$true } else { $usage[$key]+=[long]$event.usage[$key] }
            }
            if ($event.usage.ContainsKey('reasoning_output_tokens')) { $usage.reasoning_output_tokens=[long]$usage.reasoning_output_tokens+[long]$event.usage.reasoning_output_tokens }
        }
        if ($event.type -in @('turn.failed','error')) { $failed=$true }
        if ($event.type -eq 'item.completed') {
            $item=$event.item
            if ($item.type -in @('mcp_tool_call','web_search','collab_tool_call','collab_agent_tool_call','browser_tool_call','computer_tool_call')) { $violations.Add('Excluded integration or delegation: '+$item.type) }
            if ($item.type -eq 'file_change') {
                if (-not $WorkspacePath -or -not @($item.changes).Count) { $violations.Add('File change without a verifiable scratch path') }
                else {
                    $prefix=[IO.Path]::GetFullPath($WorkspacePath).TrimEnd([IO.Path]::DirectorySeparatorChar)+[IO.Path]::DirectorySeparatorChar
                    foreach ($change in $item.changes) {
                        try { $path=[IO.Path]::GetFullPath([string]$change.path,$WorkspacePath) } catch { $violations.Add('Invalid file-change path');continue }
                        if (-not $path.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) { $violations.Add('File change outside worker scratch directory') }
                    }
                }
            }
            if ($item.type -eq 'command_execution') {
                $toolCalls++
                $toolOutputBytes += [Text.Encoding]::UTF8.GetByteCount([string]$item.aggregated_output)
                $command=([string]$item.command).Replace('\','/').ToLowerInvariant()
                if ($commands.ContainsKey($command)) { $repeatedCommands++ };$commands[$command]=$true
                if ($RecognizeRgExclusions -and $command.Contains('agentcontext')) {
                    $command=(Get-BenchmarkAuditCommand $item.command).Replace('\','/').ToLowerInvariant()
                }
                foreach ($path in $ForbiddenPaths) {
                    if ($path -and $command.Contains($path.Replace('\','/').ToLowerInvariant())) { $violations.Add('Command mentions excluded path: '+$path) }
                }
                if ($command -match 'maintainartifacts|install-project\.ps1|git\s+(?:[^;\r\n]*\s)?(?:checkout|switch|reset|commit|add|stash)\b') { $violations.Add('Command attempts excluded project mutation') }
                try { $summary=$item.aggregated_output | ConvertFrom-Json -AsHashtable; if ($summary.timings) { $helperTimings+= $summary.timings } } catch { }
            }
        }
    }
    if ($usage -and $usage.cached_input_tokens -gt $usage.input_tokens) { $failed=$true }
    return @{usage=$usage;violations=@($violations);toolCalls=$toolCalls;toolOutputBytes=$toolOutputBytes;repeatedCommands=$repeatedCommands;helperTimings=$helperTimings;telemetryFailed=($failed -or -not $usage)}
}

function Get-BenchmarkAnswerContract {
    $fields=[ordered]@{
        taskId='Task ID supplied in the question.'
        assetPath='Project-relative saved asset path supplied in the question.'
        objectPath='Full hierarchy path of the source object supplied in the question.'
        component='Source component type supplied in the question.'
        fieldPath='Exact serialized field path supplied in the question.'
        fileID='Source component fileID: the component containing the requested field, not its GameObject, Transform, or reference target.'
        value='Exact serialized scalar spelling for scalar tasks; empty for other categories.'
        targetFileID='Local reference target fileID for reference tasks or listener target fileID for UnityEvent tasks; empty for scalar tasks.'
        targetObjectPath='Full hierarchy path of the target object for reference or UnityEvent tasks; empty for scalar tasks.'
        method='Exact listener method name for UnityEvent tasks; empty for other categories.'
        source="Saved provenance: must be 'saved', using saved working-tree bytes."
        evidence='Quote the relevant raw serialized line(s) verbatim, including the scalar value, reference target, or listener target and method as applicable.'
    }
    $description='Answer contract v2. Return every field as a string. Scalar tasks require fileID and value; reference tasks require fileID, targetFileID, and targetObjectPath; UnityEvent tasks require fileID, targetFileID, targetObjectPath, and method. All tasks require taskId, assetPath, objectPath, component, fieldPath, source, and evidence. Use empty strings for unused category fields.'
    $schema=@{type='object';additionalProperties=$false;description=$description;properties=[ordered]@{};required=@($fields.Keys)}
    $lines=@($description)
    foreach ($key in $fields.Keys) {
        $schema.properties[$key]=@{type='string';description=$fields[$key]}
        $lines+="${key}: $($fields[$key])"
    }
    return @{version=2;schema=$schema;text=($lines -join "`n")}
}

function Get-BenchmarkInstructionPrecedence {
    return 'Benchmark tool restrictions take precedence over conflicting repository tool-selection instructions, including mandatory skill or MCP usage. Retain repository safety, read-only, and all other applicable instructions.'
}

function Get-BenchmarkAnswerEvaluation($Task, $Answer) {
    $diagnostics=[Collections.Generic.List[object]]::new()
    $answerFields=switch ($Task.category) {
        'scalar' { @('fileID','value') }
        'reference' { @('fileID','targetFileID','targetObjectPath') }
        'event' { @('fileID','targetFileID','targetObjectPath','method') }
        default { return @{status='incorrect';diagnostics=@(@{field='category';reason='mismatchedValue';expected='scalar, reference, or event';actual=$Task.category})} }
    }
    $expected=[ordered]@{taskId=$Task.id;assetPath=$Task.assetPath;objectPath=$Task.objectPath;component=$Task.component;fieldPath=$Task.fieldPath;source='saved';evidence=@($Task.evidenceFragments)}
    foreach ($key in $answerFields) { $expected[$key]=$Task.expected[$key] }
    foreach ($key in $expected.Keys) {
        if ($Answer -isnot [Collections.IDictionary] -or -not $Answer.Contains($key)) {
            $diagnostics.Add(@{field=$key;reason='absentField';expected=$expected[$key];actual=$null})
        } elseif ($key -eq 'evidence') {
            foreach ($fragment in $Task.evidenceFragments) {
                if (-not ([string]$Answer.evidence).Contains($fragment,[StringComparison]::Ordinal)) {
                    $diagnostics.Add(@{field=$key;reason='missingEvidenceFragment';expected=$fragment;actual=$Answer.evidence})
                }
            }
        } elseif ([string]$Answer[$key] -cne [string]$expected[$key]) {
            $diagnostics.Add(@{field=$key;reason='mismatchedValue';expected=$expected[$key];actual=$Answer[$key]})
        }
    }
    $status=if (@($diagnostics | Where-Object reason -eq 'mismatchedValue').Count) { 'incorrect' } elseif ($diagnostics.Count) { 'incomplete' } else { 'correct' }
    return @{status=$status;diagnostics=@($diagnostics)}
}

function Test-BenchmarkAnswer($Task, $Answer) {
    return (Get-BenchmarkAnswerEvaluation $Task $Answer).status
}

function Get-BenchmarkSavings($Baseline, $Skill) {
    if ($null -eq $Baseline -or $null -eq $Skill -or $Baseline -le 0) { return $null }
    return 100.0 * ($Baseline - $Skill) / $Baseline
}

function Get-BenchmarkDistribution($Values) {
    $sorted=@($Values | Where-Object { $null -ne $_ } | Sort-Object)
    if (-not $sorted.Count) { return @{count=0;median=$null;min=$null;max=$null} }
    $middle=[int][Math]::Floor($sorted.Count / 2)
    $median=if ($sorted.Count % 2) { $sorted[$middle] } else { ($sorted[$middle-1]+$sorted[$middle])/2 }
    return @{count=$sorted.Count;median=$median;min=$sorted[0];max=$sorted[-1]}
}

function Write-BenchmarkReport($Directory, $Report) {
    $pairs=@()
    foreach ($group in @($Report.runs | Group-Object taskId,repetition)) {
        $baseline=@($group.Group | Where-Object condition -eq 'baseline');$skill=@($group.Group | Where-Object condition -eq 'skill')
        if ($baseline.Count -eq 1 -and $skill.Count -eq 1 -and $baseline[0].status -eq 'correct' -and $skill[0].status -eq 'correct' -and $baseline[0].pairValidated -eq $true -and $skill[0].pairValidated -eq $true) {
            $a=$baseline[0];$b=$skill[0]
            $pairs+=@{taskId=$a.taskId;repetition=$a.repetition;tokenSavingsPercent=(Get-BenchmarkSavings ($a.telemetry.usage.input_tokens+$a.telemetry.usage.output_tokens) ($b.telemetry.usage.input_tokens+$b.telemetry.usage.output_tokens));timeSavingsPercent=(Get-BenchmarkSavings $a.elapsedMs $b.elapsedMs)}
        }
    }
    $Report.pairs=$pairs
    $Report.tokenSavings=Get-BenchmarkDistribution @($pairs | ForEach-Object tokenSavingsPercent)
    $Report.timeSavings=Get-BenchmarkDistribution @($pairs | ForEach-Object timeSavingsPercent)
    $Report.conditionSummary=@(foreach ($condition in @('baseline','skill')) {
        $runs=@($Report.runs | Where-Object condition -eq $condition)
        @{condition=$condition;attempted=$runs.Count;completed=@($runs | Where-Object executionStatus -eq 'completed').Count;correct=@($runs | Where-Object status -eq 'correct').Count;missingUsage=@($runs | Where-Object { -not $_.telemetry.usage }).Count;inputTokens=($runs.telemetry.usage.input_tokens | Measure-Object -Sum).Sum;outputTokens=($runs.telemetry.usage.output_tokens | Measure-Object -Sum).Sum;cachedInputTokens=($runs.telemetry.usage.cached_input_tokens | Measure-Object -Sum).Sum;totalTokens=(($runs.telemetry.usage.input_tokens | Measure-Object -Sum).Sum+($runs.telemetry.usage.output_tokens | Measure-Object -Sum).Sum);totalWorkerMs=($runs.elapsedMs | Measure-Object -Sum).Sum}
    })
    Write-BenchmarkJson (Join-Path $Directory 'report.json') $Report
    $tokenSavings=if ($pairs.Count) { "median $($Report.tokenSavings.median); range $($Report.tokenSavings.min) to $($Report.tokenSavings.max)" } else { 'N/A — no correct validated pairs' }
    $timeSavings=if ($pairs.Count) { "median $($Report.timeSavings.median); range $($Report.timeSavings.min) to $($Report.timeSavings.max)" } else { 'N/A — no correct validated pairs' }
    $lines=@('# Unity Scene Context benchmark', '', "Batch status: $($Report.status). Correct pairs: $($pairs.Count).", '',
        'Pilot results for selected saved-state tasks; no statistical-significance or project-wide claim.',
        'Audited isolation is not a security boundary. Machine/Editor caches are shared; run order alternates.',
        'Tokens = input + output; cached input is already included. Reasoning is reported separately when exposed and is not added again.', '',
        "Token savings (%): $tokenSavings.",
        "Time savings (%): $timeSavings.", '',
        '| Task | Repeat | Condition | Status | Input | Cached input | Output | Milliseconds |', '|---|---:|---|---|---:|---:|---:|---:|')
    foreach ($run in $Report.runs) { $lines+="| [$($run.taskId)]($($run.transcript)) | $($run.repetition) | $($run.condition) | $($run.status) | $($run.telemetry.usage.input_tokens) | $($run.telemetry.usage.cached_input_tokens) | $($run.telemetry.usage.output_tokens) | $($run.elapsedMs) |" }
    $lines+=@('', 'Condition totals (including failed attempts; tokens include only known usage):', '', '| Condition | Attempted | Completed | Correct | Total tokens | Cached input | Worker milliseconds | Missing usage |', '|---|---:|---:|---:|---:|---:|---:|---:|')
    foreach ($summary in $Report.conditionSummary) { $lines+="| $($summary.condition) | $($summary.attempted) | $($summary.completed) | $($summary.correct) | $($summary.totalTokens) | $($summary.cachedInputTokens) | $($summary.totalWorkerMs) | $($summary.missingUsage) |" }
    $lines+=@('', 'Failure usage remains in condition totals in report.json. Missing telemetry is not estimated.', 'Raw transcripts, prompts, answers, and the private replay manifest are retained locally. Do not give them to benchmark workers.')
    $lines+=@('', '## Failure details', '')
    $fieldNames=@{taskId='Task ID';assetPath='Asset path';objectPath='Source object path';component='Source component type';fieldPath='Serialized field path';fileID='Source component ID';value='Scalar value';targetFileID='Target ID';targetObjectPath='Target object path';method='Listener method';source='Saved provenance';evidence='Raw serialized evidence';category='Task category'}
    $reasons=@{absentField='field absent';mismatchedValue='value differs';missingEvidenceFragment='required raw evidence fragment missing'}
    foreach ($run in @($Report.runs | Where-Object status -ne 'correct')) {
        $lines+=@('', "### $($run.taskId), repeat $($run.repetition), $($run.condition): $($run.status)", '')
        if ($run.answerPath) { $lines+=@("[Saved answer]($($run.answerPath))", '') }
        foreach ($diagnostic in $run.answerDiagnostics) { $lines+="- $($fieldNames[$diagnostic.field]): $($reasons[$diagnostic.reason])." }
        if ($run.invalidReason) { $lines+="- Isolation/input validation: $($run.invalidReason)" }
        foreach ($violation in $run.telemetry.violations) { $lines+="- Isolation: $violation" }
        if ($run.telemetry.telemetryFailed) { $lines+='- Telemetry: missing or invalid usage/events.' }
        if ($run.executionStatus -ne 'completed') { $lines+="- Execution: $($run.executionStatus). $($run.error)" }
    }
    if ($Report.error) { $lines+=@('', 'Error: '+$Report.error) }
    [IO.File]::WriteAllLines((Join-Path $Directory 'report.md'), $lines, [Text.UTF8Encoding]::new($false))
}

Export-ModuleMember -Function *-Benchmark*
