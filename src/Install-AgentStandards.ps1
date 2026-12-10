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
$managedSources = [ordered]@{
    'AGENTS.md' = 'AGENTS.md'
    'skills/domain-modeling/SKILL.md' = 'skills/engineering/domain-modeling/SKILL.md'
    'skills/grill-with-docs/SKILL.md' = 'skills/engineering/grill-with-docs/SKILL.md'
    'skills/grill-with-docs/agents/openai.yaml' = 'skills/engineering/grill-with-docs/agents/openai.yaml'
    'skills/grilling/SKILL.md' = 'skills/productivity/grilling/SKILL.md'
    'skills/review-readiness/SKILL.md' = 'skills/engineering/review-readiness/SKILL.md'
    'skills/review-readiness/agents/openai.yaml' = 'skills/engineering/review-readiness/agents/openai.yaml'
    'skills/wayfinder/SKILL.md' = 'skills/engineering/wayfinder/SKILL.md'
    'skills/wayfinder/agents/openai.yaml' = 'skills/engineering/wayfinder/agents/openai.yaml'
    'skills/ask-matt/PHASE-BOUNDARIES.md' = 'skills/engineering/ask-matt/PHASE-BOUNDARIES.md'
    'skills/ask-matt/SKILL.md' = 'skills/engineering/ask-matt/SKILL.md'
    'skills/ask-matt/agents/openai.yaml' = 'skills/engineering/ask-matt/agents/openai.yaml'
    'skills/code-review/SKILL.md' = 'skills/engineering/code-review/SKILL.md'
    'skills/code-review/agents/openai.yaml' = 'skills/engineering/code-review/agents/openai.yaml'
    'skills/codebase-design/DEEPENING.md' = 'skills/engineering/codebase-design/DEEPENING.md'
    'skills/codebase-design/DESIGN-IT-TWICE.md' = 'skills/engineering/codebase-design/DESIGN-IT-TWICE.md'
    'skills/codebase-design/SKILL.md' = 'skills/engineering/codebase-design/SKILL.md'
    'skills/codebase-design/agents/openai.yaml' = 'skills/engineering/codebase-design/agents/openai.yaml'
    'skills/diagnosing-bugs/SKILL.md' = 'skills/engineering/diagnosing-bugs/SKILL.md'
    'skills/diagnosing-bugs/agents/openai.yaml' = 'skills/engineering/diagnosing-bugs/agents/openai.yaml'
    'skills/diagnosing-bugs/scripts/hitl-loop.template.sh' = 'skills/engineering/diagnosing-bugs/scripts/hitl-loop.template.sh'
    'skills/implement-spec/SKILL.md' = 'skills/engineering/implement-spec/SKILL.md'
    'skills/implement-spec/agents/openai.yaml' = 'skills/engineering/implement-spec/agents/openai.yaml'
    'skills/implement/SKILL.md' = 'skills/engineering/implement/SKILL.md'
    'skills/implement/agents/openai.yaml' = 'skills/engineering/implement/agents/openai.yaml'
    'skills/improve-codebase-architecture/HTML-REPORT.md' = 'skills/engineering/improve-codebase-architecture/HTML-REPORT.md'
    'skills/improve-codebase-architecture/SKILL.md' = 'skills/engineering/improve-codebase-architecture/SKILL.md'
    'skills/improve-codebase-architecture/agents/openai.yaml' = 'skills/engineering/improve-codebase-architecture/agents/openai.yaml'
    'skills/pr/CREDITS.md' = 'skills/engineering/pr/CREDITS.md'
    'skills/pr/SKILL.md' = 'skills/engineering/pr/SKILL.md'
    'skills/pr/agents/openai.yaml' = 'skills/engineering/pr/agents/openai.yaml'
    'skills/prototype/LOGIC.md' = 'skills/engineering/prototype/LOGIC.md'
    'skills/prototype/SKILL.md' = 'skills/engineering/prototype/SKILL.md'
    'skills/prototype/UI.md' = 'skills/engineering/prototype/UI.md'
    'skills/prototype/agents/openai.yaml' = 'skills/engineering/prototype/agents/openai.yaml'
    'skills/research/SKILL.md' = 'skills/engineering/research/SKILL.md'
    'skills/research/agents/openai.yaml' = 'skills/engineering/research/agents/openai.yaml'
    'skills/retro/SKILL.md' = 'skills/engineering/retro/SKILL.md'
    'skills/retro/agents/openai.yaml' = 'skills/engineering/retro/agents/openai.yaml'
    'skills/setup-matt-pocock-skills/SKILL.md' = 'skills/engineering/setup-matt-pocock-skills/SKILL.md'
    'skills/setup-matt-pocock-skills/agents/openai.yaml' = 'skills/engineering/setup-matt-pocock-skills/agents/openai.yaml'
    'skills/setup-matt-pocock-skills/domain.md' = 'skills/engineering/setup-matt-pocock-skills/domain.md'
    'skills/setup-matt-pocock-skills/issue-tracker-github.md' = 'skills/engineering/setup-matt-pocock-skills/issue-tracker-github.md'
    'skills/setup-matt-pocock-skills/issue-tracker-gitlab.md' = 'skills/engineering/setup-matt-pocock-skills/issue-tracker-gitlab.md'
    'skills/setup-matt-pocock-skills/issue-tracker-local.md' = 'skills/engineering/setup-matt-pocock-skills/issue-tracker-local.md'
    'skills/setup-matt-pocock-skills/triage-labels.md' = 'skills/engineering/setup-matt-pocock-skills/triage-labels.md'
    'skills/tdd/SKILL.md' = 'skills/engineering/tdd/SKILL.md'
    'skills/tdd/agents/openai.yaml' = 'skills/engineering/tdd/agents/openai.yaml'
    'skills/tdd/mocking.md' = 'skills/engineering/tdd/mocking.md'
    'skills/tdd/tests.md' = 'skills/engineering/tdd/tests.md'
    'skills/to-spec/SKILL.md' = 'skills/engineering/to-spec/SKILL.md'
    'skills/to-spec/agents/openai.yaml' = 'skills/engineering/to-spec/agents/openai.yaml'
    'skills/to-tickets/SKILL.md' = 'skills/engineering/to-tickets/SKILL.md'
    'skills/to-tickets/agents/openai.yaml' = 'skills/engineering/to-tickets/agents/openai.yaml'
    'skills/triage/AGENT-BRIEF.md' = 'skills/engineering/triage/AGENT-BRIEF.md'
    'skills/triage/OUT-OF-SCOPE.md' = 'skills/engineering/triage/OUT-OF-SCOPE.md'
    'skills/triage/SKILL.md' = 'skills/engineering/triage/SKILL.md'
    'skills/triage/agents/openai.yaml' = 'skills/engineering/triage/agents/openai.yaml'
    'skills/wizard/SKILL.md' = 'skills/engineering/wizard/SKILL.md'
    'skills/wizard/agents/openai.yaml' = 'skills/engineering/wizard/agents/openai.yaml'
    'skills/wizard/template.sh' = 'skills/engineering/wizard/template.sh'
    'skills/MATT-POCOCK-LICENSE' = 'skills/MATT-POCOCK-LICENSE'
    'skills/grill-me/SKILL.md' = 'skills/productivity/grill-me/SKILL.md'
    'skills/grill-me/agents/openai.yaml' = 'skills/productivity/grill-me/agents/openai.yaml'
    'skills/handoff/SKILL.md' = 'skills/productivity/handoff/SKILL.md'
    'skills/handoff/agents/openai.yaml' = 'skills/productivity/handoff/agents/openai.yaml'
    'skills/teach/LEARNING-RECORD-FORMAT.md' = 'skills/productivity/teach/LEARNING-RECORD-FORMAT.md'
    'skills/teach/MISSION-FORMAT.md' = 'skills/productivity/teach/MISSION-FORMAT.md'
    'skills/teach/RESOURCES-FORMAT.md' = 'skills/productivity/teach/RESOURCES-FORMAT.md'
    'skills/teach/SKILL.md' = 'skills/productivity/teach/SKILL.md'
    'skills/teach/agents/openai.yaml' = 'skills/productivity/teach/agents/openai.yaml'
    'skills/to-questionnaire/SKILL.md' = 'skills/productivity/to-questionnaire/SKILL.md'
    'skills/to-questionnaire/agents/openai.yaml' = 'skills/productivity/to-questionnaire/agents/openai.yaml'
    'skills/wait-what/SKILL.md' = 'skills/productivity/wait-what/SKILL.md'
    'skills/wait-what/agents/openai.yaml' = 'skills/productivity/wait-what/agents/openai.yaml'
    'skills/writing-for-agents/SKILL-MECHANICS.md' = 'skills/productivity/writing-for-agents/SKILL-MECHANICS.md'
    'skills/writing-for-agents/SKILL.md' = 'skills/productivity/writing-for-agents/SKILL.md'
    'skills/writing-for-agents/agents/openai.yaml' = 'skills/productivity/writing-for-agents/agents/openai.yaml'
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

function Read-HashInventory {
    param([string] $Path)
    try {
        $document = [IO.File]::ReadAllText($Path) | ConvertFrom-Json
        $inventory = @{}
        foreach ($entry in $document.files) {
            if ($entry.path -cnotin $managedPaths -or $inventory.ContainsKey($entry.path) -or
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
    $state = Read-HashInventory $statePath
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
    if ($relativePath -eq $instructionsPath -and $useOverlay) {
        $globalText = $utf8.GetString($desiredBytes).TrimEnd() + "`n`n" + $overlayText.TrimEnd() + "`n"
        $desiredBytes = $utf8.GetBytes($globalText)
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

$stateEntries = @($plan | ForEach-Object { [ordered]@{ path = $_.Path; sha256 = $_.DesiredHash } })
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
        if ($entry.CurrentHash -ne $entry.DesiredHash) {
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
