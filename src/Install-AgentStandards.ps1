[CmdletBinding()]
param(
    [ValidateSet('Codex', 'Copilot')]
    [string] $Harness = 'Codex',
    [string] $TargetRoot,
    [string] $OverlayPath,
    [string] $AdoptionFile,
    [switch] $PortableOnly,
    [switch] $Apply
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# [IO.Path]::GetFullPath resolves relative paths against the process directory, which differs from the PowerShell location on Windows.
foreach ($name in 'TargetRoot', 'OverlayPath', 'AdoptionFile') {
    $value = Get-Variable -Name $name -ValueOnly
    if ($value) {
        Set-Variable -Name $name -Value $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($value)
    }
}
$sourceRoot = Split-Path -Parent $PSScriptRoot
$portableRoot = Join-Path $PSScriptRoot 'portable'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$initialManagedPaths = @(
    'AGENTS.md'
    'skills/domain-modeling/SKILL.md'
    'skills/grill-with-docs/SKILL.md'
    'skills/grill-with-docs/agents/openai.yaml'
    'skills/grilling/SKILL.md'
    'skills/review-readiness/SKILL.md'
    'skills/review-readiness/agents/openai.yaml'
    'skills/wayfinder/SKILL.md'
    'skills/wayfinder/agents/openai.yaml'
)
# Discover the catalog: skills/<category>/<skill>/<file> installs flat to skills/<skill>/<file>. Categories organize source only.
$managedSources = [ordered]@{ 'AGENTS.md' = 'AGENTS.md' }
$skillsSource = Join-Path $portableRoot 'skills'
$catalogFiles = @(Get-ChildItem -LiteralPath $skillsSource -File -Recurse -Force |
    ForEach-Object { 'skills/' + $_.FullName.Substring($skillsSource.Length + 1).Replace('\', '/') })
[Array]::Sort($catalogFiles, [StringComparer]::Ordinal)
$skillCategories = @{}
foreach ($sourcePath in $catalogFiles) {
    if ($sourcePath -cmatch '^skills/[^/]+-LICENSE$') {
        $managedSources[$sourcePath] = $sourcePath
        continue
    }
    if ($sourcePath -cnotmatch '^skills/([^/]+)/([^/]+)/(.+)$') {
        throw "Catalog file is outside a skills/<category>/<skill>/ folder: $sourcePath"
    }
    $category, $skill, $rest = $Matches[1], $Matches[2], $Matches[3]
    if ($skillCategories.ContainsKey($skill) -and $skillCategories[$skill] -cne $category) {
        throw "Skill '$skill' exists in both '$($skillCategories[$skill])' and '$category'; skill names must be unique."
    }
    $skillCategories[$skill] = $category
    $managedSources["skills/$skill/$rest"] = $sourcePath
}
foreach ($skill in $skillCategories.Keys) {
    if (-not $managedSources.Contains("skills/$skill/SKILL.md")) {
        throw "Skill folder '$($skillCategories[$skill])/$skill' has no SKILL.md."
    }
}

# Copilot reads user-level instructions from copilot-instructions.md and invocation policy from SKILL.md frontmatter, so Codex UI metadata is not installed there.
$instructionsPath = 'AGENTS.md'
if ($Harness -eq 'Copilot') {
    $instructionsPath = 'copilot-instructions.md'
    $codexSources = $managedSources
    $managedSources = [ordered]@{}
    foreach ($relativePath in $codexSources.Keys) {
        if ($relativePath -like '*/agents/openai.yaml') { continue }
        $destination = if ($relativePath -eq 'AGENTS.md') { $instructionsPath } else { $relativePath }
        $managedSources[$destination] = $codexSources[$relativePath]
    }
    $initialManagedPaths = @($instructionsPath)
}
if (-not $TargetRoot) {
    $TargetRoot = Join-Path ([Environment]::GetFolderPath('UserProfile')) ('.' + $Harness.ToLowerInvariant())
}
$managedPaths = @($managedSources.Keys)

function Get-ContentHash {
    param([byte[]] $Bytes)
    $algorithm = [Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($algorithm.ComputeHash($Bytes))).Replace('-', '').ToLowerInvariant()
    }
    finally {
        $algorithm.Dispose()
    }
}

function Assert-PlainPath {
    param([string] $Path)
    $candidate = [IO.Path]::GetFullPath($Path)
    $leafPath = $candidate
    while ($candidate) {
        $item = Get-Item -LiteralPath $candidate -Force -ErrorAction SilentlyContinue
        if ($null -ne $item) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Refusing reparse point: $candidate"
            }
            if ($candidate -ne $leafPath -and -not $item.PSIsContainer) {
                throw "Parent is not a directory: $candidate"
            }
        }
        $candidate = Split-Path -Parent $candidate
    }
}

function Remove-EmptySkillFolders {
    # Walk up from a removed file and delete folders left empty, stopping at the skills root. Folders holding anything else stay.
    param([string] $Folder)
    $skillsRoot = [IO.Path]::GetFullPath((Join-Path $TargetRoot 'skills'))
    $current = [IO.Path]::GetFullPath($Folder)
    while ($current.StartsWith($skillsRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::Ordinal) -and
        (Test-Path -LiteralPath $current -PathType Container) -and
        @(Get-ChildItem -LiteralPath $current -Force).Count -eq 0) {
        [IO.Directory]::Delete($current)
        $current = Split-Path -Parent $current
    }
}

function Read-HashInventory {
    # State may list skill files the catalog no longer has, so they can be removed; adoption may name only current paths.
    param([string] $Path, [switch] $AllowRetiredSkills)
    try {
        $document = [IO.File]::ReadAllText($Path) | ConvertFrom-Json
        $inventory = @{}
        foreach ($entry in $document.files) {
            $retiredSkill = $AllowRetiredSkills -and $entry.path -cmatch '^skills(/(?!\.\.?(/|$))[A-Za-z0-9._-]+)+$'
            if (($entry.path -cnotin $managedPaths -and -not $retiredSkill) -or $inventory.ContainsKey($entry.path) -or
                $entry.sha256 -notmatch '^[a-fA-F0-9]{64}$') {
                throw 'Expected unique allowlisted paths and SHA-256 values.'
            }
            $inventory[$entry.path] = $entry.sha256.ToLowerInvariant()
        }
        return @{ Document = $document; Hashes = $inventory }
    }
    catch {
        throw "Invalid inventory '$Path': $($_.Exception.Message)"
    }
}

$TargetRoot = [IO.Path]::GetFullPath($TargetRoot)
$sourceFull = [IO.Path]::GetFullPath($sourceRoot).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
$targetFull = $TargetRoot.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
if ($targetFull.Equals($sourceFull, [StringComparison]::OrdinalIgnoreCase) -or
    $targetFull.StartsWith($sourceFull + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -or
    $sourceFull.StartsWith($targetFull + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Source and target directories must not overlap.'
}
Assert-PlainPath $TargetRoot
if ((Test-Path -LiteralPath $TargetRoot) -and -not (Test-Path -LiteralPath $TargetRoot -PathType Container)) {
    throw "Target is not a directory: $TargetRoot"
}

# The local overlay is optional: an explicit -OverlayPath must exist, the default is used only when present, and -PortableOnly skips it.
$useOverlay = $false
if ($PortableOnly -and $OverlayPath) {
    throw 'Choose an overlay or -PortableOnly, not both.'
}
if (-not $PortableOnly) {
    $explicitOverlay = [bool]$OverlayPath
    if (-not $explicitOverlay) {
        $OverlayPath = Join-Path $sourceRoot '.local/AGENTS.overlay.md'
    }
    $OverlayPath = [IO.Path]::GetFullPath($OverlayPath)
    if (Test-Path -LiteralPath $OverlayPath -PathType Leaf) {
        Assert-PlainPath $OverlayPath
        $overlayText = [IO.File]::ReadAllText($OverlayPath)
        if ([string]::IsNullOrWhiteSpace($overlayText)) {
            throw 'Local overlay must not be empty.'
        }
        $useOverlay = $true
    }
    elseif ($explicitOverlay) {
        throw "Local overlay missing: $OverlayPath"
    }
}

$statePath = Join-Path $TargetRoot '.agent-standards/state.json'
Assert-PlainPath $statePath
$baseline = @{}
$hasState = Test-Path -LiteralPath $statePath -PathType Leaf
if ((Test-Path -LiteralPath $statePath) -and -not $hasState) {
    throw "State path is not a file: $statePath"
}
if ($hasState) {
    $state = Read-HashInventory $statePath -AllowRetiredSkills
    $missingInitialPaths = @($initialManagedPaths | Where-Object { -not $state.Hashes.ContainsKey($_) })
    if ($state.Document.version -ne 1 -or $missingInitialPaths.Count -gt 0 -or
        $state.Document.overlayRequired -isnot [bool]) {
        throw 'Unsupported or incomplete installer state; restore the known baseline before continuing.'
    }
    $baseline = $state.Hashes
    if ($AdoptionFile) {
        throw '-AdoptionFile is only for initial adoption, never for overriding a baseline.'
    }
}
$adoption = @{}
if ($AdoptionFile) {
    Assert-PlainPath $AdoptionFile
    $adoption = (Read-HashInventory ([IO.Path]::GetFullPath($AdoptionFile))).Hashes
}

$plan = foreach ($relativePath in $managedPaths) {
    $sourcePath = Join-Path $portableRoot $managedSources[$relativePath]
    $installedPath = Join-Path $TargetRoot $relativePath
    Assert-PlainPath $sourcePath
    Assert-PlainPath $installedPath
    $desiredBytes = [IO.File]::ReadAllBytes($sourcePath)
    if ($relativePath -eq $instructionsPath) {
        # Instructions = shared standards, then this harness's section, then the local overlay.
        $parts = @($utf8.GetString($desiredBytes))
        $harnessSection = Join-Path $PSScriptRoot ('harness/' + $Harness.ToLowerInvariant() + '.md')
        Assert-PlainPath $harnessSection
        if (Test-Path -LiteralPath $harnessSection -PathType Leaf) { $parts += [IO.File]::ReadAllText($harnessSection) }
        if ($useOverlay) { $parts += $overlayText }
        $desiredBytes = $utf8.GetBytes((@($parts | ForEach-Object { $_.Trim() }) -join "`n`n") + "`n")
    }
    $desiredHash = Get-ContentHash $desiredBytes
    $exists = Test-Path -LiteralPath $installedPath -PathType Leaf
    if ((Test-Path -LiteralPath $installedPath) -and -not $exists) {
        throw "Managed destination is not a file: $installedPath"
    }
    $currentHash = if ($exists) { Get-ContentHash ([IO.File]::ReadAllBytes($installedPath)) } else { $null }
    if ($baseline.ContainsKey($relativePath)) {
        if ($currentHash -ne $baseline[$relativePath]) {
            throw "Installed drift at '$relativePath'; no files changed. Compare with the baseline and reconcile explicitly at source."
        }
    }
    elseif ($exists) {
        if ($hasState) {
            throw "Newly managed destination '$relativePath' already exists; no files changed. Preserve it outside the managed path and reconcile explicitly at source before retrying."
        }
        if (-not $adoption.ContainsKey($relativePath) -or $adoption[$relativePath] -ne $currentHash) {
            throw "Unowned installed file '$relativePath'; explicit reviewed SHA-256 adoption required. No files changed."
        }
    }
    elseif ($adoption.ContainsKey($relativePath)) {
        throw "Adoption expected an existing file at '$relativePath'; no files changed."
    }
    $action = if (-not $exists) { 'Create' } elseif ($currentHash -ne $desiredHash) { 'Update' } else { 'Unchanged' }
    if (-not $hasState -and $exists) { $action = 'AdoptAnd' + $action }
    [pscustomobject]@{
        Path = $relativePath
        Action = $action
        CurrentHash = $currentHash
        DesiredHash = $desiredHash
        Destination = $installedPath
        Bytes = $desiredBytes
    }
}

# Owned files whose source left the catalog are removed, so a deleted or renamed skill cannot linger. Edited copies refuse the run like any drift.
$retiredPaths = @($baseline.Keys | Where-Object { $_ -cnotin $managedPaths })
[Array]::Sort($retiredPaths, [StringComparer]::Ordinal)
$plan = @($plan) + @(foreach ($relativePath in $retiredPaths) {
    $installedPath = Join-Path $TargetRoot $relativePath
    Assert-PlainPath $installedPath
    $exists = Test-Path -LiteralPath $installedPath -PathType Leaf
    if ((Test-Path -LiteralPath $installedPath) -and -not $exists) {
        throw "Retired destination is not a file: $installedPath"
    }
    $currentHash = if ($exists) { Get-ContentHash ([IO.File]::ReadAllBytes($installedPath)) } else { $null }
    if ($exists -and $currentHash -ne $baseline[$relativePath]) {
        throw "Installed drift at retired '$relativePath'; no files changed. Preserve your edits outside the managed path, then delete the file before retrying."
    }
    [pscustomobject]@{
        Path = $relativePath
        Action = if ($exists) { 'Remove' } else { 'AlreadyRemoved' }
        CurrentHash = $currentHash
        DesiredHash = $null
        Destination = $installedPath
        Bytes = $null
    }
})

$stateEntries = @($plan | Where-Object { $null -ne $_.DesiredHash } | ForEach-Object { [ordered]@{ path = $_.Path; sha256 = $_.DesiredHash } })
$stateText = ([ordered]@{ version = 1; overlayRequired = $useOverlay; files = $stateEntries } | ConvertTo-Json -Depth 5) + "`n"
$stateBytes = $utf8.GetBytes($stateText)
$stateChanged = -not $hasState -or (Get-ContentHash ([IO.File]::ReadAllBytes($statePath))) -ne (Get-ContentHash $stateBytes)

if ($Apply) {
    foreach ($entry in $plan) {
        Assert-PlainPath $entry.Destination
        $presentHash = if (Test-Path -LiteralPath $entry.Destination -PathType Leaf) {
            Get-ContentHash ([IO.File]::ReadAllBytes($entry.Destination))
        } else { $null }
        if ($presentHash -ne $entry.CurrentHash) {
            throw "Destination changed during planning: $($entry.Path). No files changed."
        }
    }
    foreach ($entry in $plan) {
        if ($null -eq $entry.DesiredHash) {
            if ($null -ne $entry.CurrentHash) {
                [IO.File]::Delete($entry.Destination)
                Remove-EmptySkillFolders (Split-Path -Parent $entry.Destination)
            }
        }
        elseif ($entry.CurrentHash -ne $entry.DesiredHash) {
            [IO.Directory]::CreateDirectory((Split-Path -Parent $entry.Destination)) | Out-Null
            [IO.File]::WriteAllBytes($entry.Destination, $entry.Bytes)
        }
    }
    if ($stateChanged) {
        [IO.Directory]::CreateDirectory((Split-Path -Parent $statePath)) | Out-Null
        [IO.File]::WriteAllBytes($statePath, $stateBytes)
    }
}

$plan | Select-Object Path, Action, CurrentHash, DesiredHash
[pscustomobject]@{
    Mode = if ($Apply) { 'Applied' } else { 'DryRun' }
    Harness = $Harness
    TargetRoot = $TargetRoot
    StateChanged = $stateChanged
    Overlay = if ($useOverlay) { $OverlayPath } else { 'None' }
}
