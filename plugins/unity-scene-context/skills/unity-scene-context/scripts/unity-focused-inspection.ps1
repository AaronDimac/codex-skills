#requires -Version 7.6
#requires -PSEdition Core

function Get-FocusedText($Node) {
    if ($Node.Kind -ne 'scalar') { return $null }
    if ($Node.Value -is [string]) { return $Node.Value }
    return $Node.Spelling
}

function Get-FocusedReference($Node, $Document) {
    if (-not $Node.Map -or -not $Node.Map.ContainsKey('fileID')) { return $null }
    $id = [UnitySerialized.Reader]::Ref($Node)
    $guid = Get-FocusedText $Node.Map['guid']
    $resolution = if ($guid -and $guid -notmatch '^0+$') { 'external' }
        elseif ($id -ceq '0') { 'null' }
        elseif ($id -and $Document.ByID.ContainsKey($id)) { 'local' }
        else { 'unresolved' }
    $result = [ordered]@{state='reference';fileID=$id;resolution=$resolution}
    $spelling=Get-FocusedText $Node.Map['fileID']
    if ($spelling -and $spelling -cne $id) { $result.fileIDSpelling=$spelling }
    if ($guid) { $result.guid=$guid }
    return $result
}

function Get-FocusedOwner($Record, $Document) {
    $owner=$Record
    if ($Record.ClassID -cne '1') {
        $ownerRef=Get-FocusedReference $Record.Fields['m_GameObject'] $Document
        if ($ownerRef.resolution -cne 'local') { return $null }
        $owner=$Document.ByID[$ownerRef.fileID]
        if ($owner.ClassID -cne '1') { return $null }
    }
    return [ordered]@{fileID=$owner.FileID;name=(Get-FocusedText $owner.Fields['m_Name'])}
}

function Get-FocusedCallbackArgument($Listener, $Document) {
    $mode = 0
    if (-not [int]::TryParse($Listener['m_Mode'].Spelling, [ref]$mode)) { return $null }
    $kind, $field = switch ($mode) {
        2 { 'object', 'm_ObjectArgument' }
        3 { 'int', 'm_IntArgument' }
        4 { 'float', 'm_FloatArgument' }
        5 { 'string', 'm_StringArgument' }
        6 { 'bool', 'm_BoolArgument' }
        default { return $null }
    }
    $arguments = $Listener['m_Arguments']
    $node = if ($arguments.Map) { $arguments.Map[$field] }
    $argument = [ordered]@{kind=$kind;state='missing';value=$null}
    if (-not $node) { return $argument }
    if ($kind -ceq 'object') {
        $reference = Get-FocusedReference $node $Document
        if (-not $reference) { $argument.state='unsupported'; return $argument }
        $argument.state='present'; $argument.value=$reference
        $type = Get-FocusedText $arguments.Map['m_ObjectArgumentAssemblyTypeName']
        if ($null -ne $type) { $argument.declaredType=$type }
    } elseif ($node.Kind -ceq 'null') {
        $argument.state='null'
    } elseif ($node.Kind -ceq 'scalar') {
        $argument.state='present'
        $argument.value=if ($kind -ceq 'string') { Get-FocusedText $node } else { $node.Spelling }
        if ($kind -ceq 'string' -and $node.Spelling -cne $argument.value) { $argument.spelling=$node.Spelling }
    } else { $argument.state='unsupported' }
    return $argument
}

function Get-AuthoredObject($Record, $Document) {
    $row=[ordered]@{
        name=Get-FocusedText $Record.Fields['m_Name']
        fileID=$Record.FileID
        active=Get-FocusedText $Record.Fields['m_IsActive']
    }
    $transform=$Document.TransformByOwner[$Record.FileID]
    # Do not attribute the first transform on ambiguous or external ownership.
    if (-not $transform -or $transform.Stripped -or
        $Document.Warnings -contains 'Ambiguous authored Transform owner' -or
        (Get-FocusedReference $transform.Fields['m_GameObject'] $Document).resolution -cne 'local') { return $row }
    $row.transformFileID=$transform.FileID
    $position=$transform.Root.Map['m_LocalPosition'].Map
    if ($position) {
        $row.localPosition=[ordered]@{}
        foreach ($axis in 'x','y','z') { $row.localPosition[$axis]=Get-FocusedText $position[$axis] }
    }
    $parent=Get-FocusedReference $transform.Fields['m_Father'] $Document
    if ($parent.resolution -ceq 'null') { $row.parentTransformFileID='0' }
    if ($parent.resolution -ceq 'local') {
        $target=$Document.ByID[$parent.fileID]
        if ($target.Class -cin 'Transform','RectTransform') {
            $row.parentTransformFileID=$target.FileID
            if (-not $target.Stripped) { $row.parent=Get-FocusedOwner $target $Document }
        }
    }
    return $row
}

function Get-FocusedAssetInspection($Context, $Snapshot, $Query, [int]$MaxGroups) {
    $operation=if ($Query.callback) { 'callback' } elseif ($Query.objectNames) { 'objectNames' } else { 'prefabSources' }
    if ($operation -ceq 'objectNames') {
        $names=[Collections.Generic.HashSet[string]]::new([string[]]$Query.objectNames,[StringComparer]::Ordinal)
    }
    $result=New-SerializedResult $Context $operation
    $result.Remove('groups')
    $result.source=$Snapshot.Identity
    $result.totalMatches=0
    $result.omissions.matches=0
    $result.matches=[Collections.Generic.List[object]]::new()
    $document=$Snapshot.Document
    $result.warnings=@($document.Warnings)
    if (-not $document.Complete) { $result.success=$false; $result.coverage='incomplete' }
    $malformedPrefabSource=$false
    $malformedCallback=$false
    foreach ($record in $document.Objects) {
        if ($operation -ceq 'objectNames') {
            if ($record.ClassID -cne '1' -or $record.Stripped -or
                -not $names.Contains((Get-FocusedText $record.Fields['m_Name']))) { continue }
            $result.totalMatches++
            if ($result.matches.Count -lt $MaxGroups) {
                $result.matches.Add((Get-AuthoredObject $record $document))
            }
            continue
        }
        if ($operation -ceq 'prefabSources') {
            $selector=$Query.prefabSources
            if ($record.ClassID -cne '1001' -or $record.Stripped -or ($selector.instanceFileID -and $record.FileID -cne $selector.instanceFileID)) { continue }
            if (-not $record.Root.Map.ContainsKey('m_SourcePrefab')) { continue }
            $reference=Get-FocusedReference $record.Root.Map['m_SourcePrefab'] $document
            if (-not $reference.fileID) { $malformedPrefabSource=$true; continue }
            if ($selector.guid -and $reference.guid -ine $selector.guid) { continue }
            $result.totalMatches++
            if ($result.matches.Count -lt $MaxGroups) {
                $result.matches.Add([ordered]@{instanceFileID=$record.FileID;sourcePrefab=$reference})
            }
            continue
        }
        $selector=$Query.callback
        if ($selector.sourceFileID -and $record.FileID -cne $selector.sourceFileID) { continue }
        $owner=Get-FocusedOwner $record $document
        if ($selector.ownerName -and $owner.name -cne $selector.ownerName) { continue }
        foreach ($field in $record.Fields.GetEnumerator()) {
            if ($field.Key -cnotmatch '^(.+)\.m_PersistentCalls\.m_Calls\[([0-9]+)\]$') { continue }
            if (-not $field.Value.Map) { $malformedCallback=$true; continue }
            $eventField=$Matches[1]; $listenerIndex=[int]$Matches[2]
            $listener=$field.Value.Map
            $method=Get-FocusedText $listener['m_MethodName']
            if ($selector.method -and $method -cne $selector.method) { continue }
            $result.totalMatches++
            if ($result.matches.Count -ge $MaxGroups) { continue }
            $target=Get-FocusedReference $listener['m_Target'] $document
            $match=[ordered]@{sourceOwner=$owner;sourceComponentFileID=$record.FileID;eventField=$eventField;listenerIndex=$listenerIndex
                method=$method;mode=$listener['m_Mode'].Spelling;callState=$listener['m_CallState'].Spelling;target=$target}
            $argument=Get-FocusedCallbackArgument $listener $document
            if ($argument) { $match.argument=$argument }
            if ($target.resolution -ceq 'local') {
                $targetRecord=$document.ByID[$target.fileID]
                $match.targetOwner=Get-FocusedOwner $targetRecord $document
                if ($targetRecord.Fields.ContainsKey('m_Script')) { $match.targetScript=Get-FocusedReference $targetRecord.Fields['m_Script'] $document }
            }
            $result.matches.Add($match)
        }
    }
    if ($malformedPrefabSource -or $malformedCallback) {
        $result.success=$false
        $result.coverage='incomplete'
        $result.warnings+=if ($malformedPrefabSource) { 'A selected PrefabInstance has a malformed m_SourcePrefab.' }
            else { 'A selected event has a malformed persistent call.' }
    }
    $result.matches=$result.matches.ToArray()
    $result.omissions.matches=$result.totalMatches-$result.matches.Count
    if ($result.omissions.matches -and $result.coverage -ceq 'complete') { $result.coverage='partial' }
    return $result
}
