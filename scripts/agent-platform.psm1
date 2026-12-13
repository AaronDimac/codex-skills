#requires -Version 7.6
#requires -PSEdition Core
# Shipped in both the skill and repository scripts; validate-plugins.py checks parity.

function Get-AgentPowerShellPath {
    Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
}

function Get-AgentPathComparison {
    if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
}

function Get-AgentPathComparer {
    if ($IsWindows) { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }
}

function ConvertTo-AgentFullPath {
    param([Parameter(Mandatory)][string]$Path)
    # Resolve existing ancestors, including macOS /var and /tmp aliases, without
    # requiring the final path to exist. Callers separately reject links below
    # their trusted root before accessing managed content.
    $activeLinks = [Collections.Generic.HashSet[string]]::new((Get-AgentPathComparer))
    function Resolve-Ancestors([string]$Candidate) {
        $full = [IO.Path]::GetFullPath($Candidate)
        $root = [IO.Path]::GetPathRoot($full)
        $current = $root
        foreach ($part in $full.Substring($root.Length).Split([IO.Path]::DirectorySeparatorChar, [StringSplitOptions]::RemoveEmptyEntries)) {
            $current = [IO.Path]::Combine($current, $part)
            $item = Get-Item -LiteralPath $current -Force -ErrorAction SilentlyContinue
            if ($item -and $item.LinkTarget) {
                $link = $current
                if (-not $activeLinks.Add($link)) { throw "Circular linked path: $link" }
                try {
                    $target = $item.ResolveLinkTarget($true)
                    if (-not $target) { throw "Cannot resolve linked path: $link" }
                    $current = Resolve-Ancestors $target.FullName
                } finally { [void]$activeLinks.Remove($link) }
            }
        }
        if ($current.Length -gt $root.Length) { $current = $current.TrimEnd([IO.Path]::DirectorySeparatorChar) }
        $current
    }
    Resolve-Ancestors $Path
}

function Test-AgentPathEqual {
    param([string]$Left, [string]$Right)
    [string]::Equals((ConvertTo-AgentFullPath $Left), (ConvertTo-AgentFullPath $Right), (Get-AgentPathComparison))
}

function Assert-AgentPathWithinRoot {
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Path)
    $lexicalBase = [IO.Path]::GetFullPath($Root).TrimEnd([IO.Path]::DirectorySeparatorChar)
    $base = ConvertTo-AgentFullPath $Root
    # Check the lexical path before resolving links, so a link cannot disguise
    # traversal through another managed tree.
    $full = [IO.Path]::GetFullPath($Path)
    $lexicalPrefix = $lexicalBase + [IO.Path]::DirectorySeparatorChar
    if ($full.StartsWith($lexicalPrefix, (Get-AgentPathComparison))) {
        $full = Join-Path $base $full.Substring($lexicalPrefix.Length)
    }
    $prefix = $base.TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if (-not $full.StartsWith($prefix, (Get-AgentPathComparison))) {
        # An exporter may spell an ancestor alias differently from the client
        # (e.g. /var versus /private/var). Locate that same root, checking every
        # descendant before rebasing; never resolve a link within the tree.
        $anchor = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Path))
        $resolvedAnchor = $null
        while ($anchor) {
            if (Test-AgentPathEqual $anchor $base) { $resolvedAnchor = $anchor; break }
            $anchor = [IO.Path]::GetDirectoryName($anchor)
        }
        if ($resolvedAnchor) {
            $cursor = [IO.Path]::GetFullPath($Path)
            while ($cursor.Length -gt $resolvedAnchor.Length) {
                $item = Get-Item -LiteralPath $cursor -Force -ErrorAction SilentlyContinue
                if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Linked paths beneath the root are unsupported: $cursor" }
                $cursor = [IO.Path]::GetDirectoryName($cursor)
            }
            $full = Join-Path $base ([IO.Path]::GetRelativePath($resolvedAnchor, [IO.Path]::GetFullPath($Path)))
        }
    }
    if (-not $full.StartsWith($prefix, (Get-AgentPathComparison))) { throw "Path escapes its root: $Path" }
    $cursor = $full
    while ($cursor.Length -gt $base.Length) {
        $item = Get-Item -LiteralPath $cursor -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Linked paths beneath the root are unsupported: $cursor" }
        $cursor = [IO.Path]::GetDirectoryName($cursor)
    }
    $full
}

function Assert-AgentPlainPath {
    param([string]$Path)
    $cursor = [IO.Path]::GetFullPath($Path)
    $initial=$cursor
    while ($cursor) {
        if (Test-Path -LiteralPath $cursor) {
            $item = Get-Item -LiteralPath $cursor -Force
            if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -and -not ($IsMacOS -and $cursor -cin @('/var','/tmp','/etc'))) { throw "Linked paths are not supported by the installer: $cursor" }
            if($cursor -ne $initial -and -not $item.PSIsContainer){throw "An installation parent is a file: $cursor"}
        }
        $parent = Split-Path -Parent $cursor
        if ($parent -eq $cursor) { break }
        $cursor = $parent
    }
}

function Add-AgentGitExclusion {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Entry)
    if ($Entry.Contains("`n") -or $Entry.Contains("`r")) { throw 'Git exclusion paths cannot contain newlines.' }
    $stream = [IO.File]::Open($Path, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    try {
        $prefix = ''
        if ($stream.Length -gt 0) {
            [void]$stream.Seek(-1, [IO.SeekOrigin]::End)
            if ($stream.ReadByte() -ne 10) { $prefix = "`n" }
        }
        [void]$stream.Seek(0, [IO.SeekOrigin]::End)
        $bytes = [Text.Encoding]::UTF8.GetBytes("${prefix}# agent-skills-managed`n$Entry`n")
        $stream.Write($bytes, 0, $bytes.Length)
    } finally { $stream.Dispose() }
}

Export-ModuleMember -Function Get-AgentPowerShellPath, Get-AgentPathComparison, Get-AgentPathComparer, ConvertTo-AgentFullPath, Test-AgentPathEqual, Assert-AgentPathWithinRoot, Assert-AgentPlainPath, Add-AgentGitExclusion
