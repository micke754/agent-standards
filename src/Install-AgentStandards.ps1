#Requires -Version 7.0
[CmdletBinding()]
param(
    [ValidateSet('Codex', 'Copilot', 'Claude', 'Pi', 'All')]
    [string[]] $Harness = @('Codex'),
    [string] $HomeRoot,
    # $PROFILE is a built-in PowerShell variable, so the parameter is -Profile but the variable is $ProfileName.
    [Alias('Profile')]
    [string] $ProfileName,
    [string] $AdoptionFile,
    [switch] $SharedInstructions,
    [switch] $Apply
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# [IO.Path]::GetFullPath resolves relative paths against the process directory, which differs from the PowerShell location on Windows.
foreach ($name in 'HomeRoot', 'AdoptionFile') {
    $value = Get-Variable -Name $name -ValueOnly
    if ($value) {
        Set-Variable -Name $name -Value $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($value)
    }
}
$sourceRoot = Split-Path -Parent $PSScriptRoot
$portableRoot = Join-Path $PSScriptRoot 'portable'
$utf8 = New-Object System.Text.UTF8Encoding($false)

# Where each harness looks. Codex, Copilot and Pi read skills from ~/.agents/skills; Claude Code reads only its own folder, so it gets a copy.
$harnessLayouts = [ordered]@{
    codex = @{ EnvVar = 'CODEX_HOME'; Default = '.codex'; Instructions = 'AGENTS.md'; CopySkills = $false }
    copilot = @{ EnvVar = 'COPILOT_HOME'; Default = '.copilot'; Instructions = 'copilot-instructions.md'; CopySkills = $false }
    claude = @{ EnvVar = 'CLAUDE_CONFIG_DIR'; Default = '.claude'; Instructions = 'CLAUDE.md'; CopySkills = $true }
    pi = @{ EnvVar = 'PI_CODING_AGENT_DIR'; Default = '.pi/agent'; Instructions = 'AGENTS.md'; CopySkills = $false }
}
$selectedHarnesses = if ($Harness -contains 'All') { @($harnessLayouts.Keys) } else {
    @($harnessLayouts.Keys | Where-Object { $Harness -contains $_ })
}

# Version 1 installs predate ~/.agents and kept skills under ~/.codex or ~/.copilot. Their baselines must still list these paths.
$legacyInitialPaths = @{
    codex = @(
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
    copilot = @('copilot-instructions.md')
}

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
    # Refuse links and non-folder parents from Path up to, but not including, Boundary. Links above a managed folder,
    # such as macOS /var or a symlinked home, cannot redirect writes inside it, so they are allowed.
    param([string] $Path, [string] $Boundary)
    $candidate = [IO.Path]::GetFullPath($Path).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $stop = [IO.Path]::GetFullPath($Boundary).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    if (-not $candidate.StartsWith($stop + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Path is outside '$stop': $candidate"
    }
    $leafPath = $candidate
    while ($candidate -and -not $candidate.Equals($stop, [StringComparison]::OrdinalIgnoreCase)) {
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

function Assert-NoOverlap {
    param([string] $Root)
    $source = [IO.Path]::GetFullPath($sourceRoot).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $target = $Root.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    if ($target.Equals($source, [StringComparison]::OrdinalIgnoreCase) -or
        $target.StartsWith($source + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -or
        $source.StartsWith($target + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Source and target directories must not overlap: $Root"
    }
}

function Remove-EmptySkillFolders {
    # Walk up from a removed file and delete folders left empty, stopping at the skills root. Folders holding anything else stay.
    param([string] $Root, [string] $Folder)
    $skillsRoot = [IO.Path]::GetFullPath((Join-Path $Root 'skills'))
    $current = [IO.Path]::GetFullPath($Folder)
    while ($current.StartsWith($skillsRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::Ordinal) -and
        (Test-Path -LiteralPath $current -PathType Container) -and
        @(Get-ChildItem -LiteralPath $current -Force).Count -eq 0) {
        [IO.Directory]::Delete($current)
        $current = Split-Path -Parent $current
    }
}

function Read-Json {
    param([string] $Path)
    try { return [IO.File]::ReadAllText($Path) | ConvertFrom-Json }
    catch { throw "Invalid inventory '$Path': $($_.Exception.Message)" }
}

function Test-HashEntry {
    param($Entry)
    return $Entry.PSObject.Properties['path'] -and $Entry.PSObject.Properties['sha256'] -and
        $Entry.path -is [string] -and $Entry.sha256 -match '^[a-fA-F0-9]{64}$'
}

# --- Catalog ---------------------------------------------------------------
# skills/<category>/<skill>/<file> installs flat to skills/<skill>/<file>. Categories organize source only.
$skillSources = [ordered]@{}
$skillsSource = Join-Path $portableRoot 'skills'
$catalogFiles = @(Get-ChildItem -LiteralPath $skillsSource -File -Recurse -Force |
    ForEach-Object { 'skills/' + $_.FullName.Substring($skillsSource.Length + 1).Replace('\', '/') })
[Array]::Sort($catalogFiles, [StringComparer]::Ordinal)
$skillCategories = @{}
foreach ($sourcePath in $catalogFiles) {
    if ($sourcePath -cmatch '^skills/[^/]+-LICENSE$') {
        $skillSources[$sourcePath] = Join-Path $portableRoot $sourcePath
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
    $skillSources["skills/$skill/$rest"] = Join-Path $portableRoot $sourcePath
}
foreach ($skill in $skillCategories.Keys) {
    $skillFile = "skills/$skill/SKILL.md"
    if (-not $skillSources.Contains($skillFile)) {
        throw "Skill folder '$($skillCategories[$skill])/$skill' has no SKILL.md."
    }
    # Codex reads invocation policy from agents/openai.yaml; the other harnesses read SKILL.md frontmatter. They must agree.
    $metadata = "skills/$skill/agents/openai.yaml"
    $codexManual = $skillSources.Contains($metadata) -and
        [IO.File]::ReadAllText($skillSources[$metadata]) -match 'allow_implicit_invocation:\s*false'
    $frontmatter = [regex]::Match([IO.File]::ReadAllText($skillSources[$skillFile]), '\A---\r?\n[\s\S]*?\r?\n---').Value
    $otherManual = $frontmatter -match '(?m)^disable-model-invocation:\s*true\s*$'
    if ($codexManual -ne $otherManual) {
        throw "Skill '$skill' invocation policy differs: agents/openai.yaml allow_implicit_invocation: false requires SKILL.md disable-model-invocation: true, and the reverse."
    }
}

# --- Instructions ----------------------------------------------------------
# A profile adds versioned machine-specific rules, such as a work machine's tool restrictions, to every instructions file.
$profileText = $null
if ($ProfileName) {
    $profilesRoot = Join-Path $PSScriptRoot 'profiles'
    $available = @(Get-ChildItem -LiteralPath $profilesRoot -Filter '*.md' -File -ErrorAction SilentlyContinue | ForEach-Object { $_.BaseName } | Sort-Object)
    if ($ProfileName -cnotmatch '^[a-z0-9-]+$' -or $ProfileName -cnotin $available) {
        throw "Unknown profile '$ProfileName'. Available: $(if ($available) { $available -join ', ' } else { 'none' })."
    }
    $profilePath = Join-Path $profilesRoot "$ProfileName.md"
    Assert-PlainPath $profilePath $sourceRoot
    $profileText = [IO.File]::ReadAllText($profilePath)
    if ([string]::IsNullOrWhiteSpace($profileText)) {
        throw "Profile '$ProfileName' must not be empty."
    }
}

# The writing rules come from the unslop skill, so /unslop and the always-on rules cannot drift apart.
if (-not $skillSources.Contains('skills/unslop/SKILL.md')) {
    throw 'The catalog must contain skills/<category>/unslop/SKILL.md; installed instructions include its rules.'
}
$unslopBody = [IO.File]::ReadAllText($skillSources['skills/unslop/SKILL.md']) -replace '\A---\r?\n[\s\S]*?\r?\n---\r?\n', ''
$writingRules = "## Writing rules`n`nApply the unslop rules below to all prose you write: replies, documents, comments, commit message bodies and pull request text. The Communication section's exceptions take precedence. The ``unslop`` skill holds the same rules for rewriting a specific text.`n`n" +
    ($unslopBody.Trim() -creplace '(?m)^#', '###')

function Get-InstructionsBytes {
    # Instructions = shared standards, the writing rules, then the selected profile.
    $parts = @([IO.File]::ReadAllText((Join-Path $portableRoot 'AGENTS.md')), $writingRules)
    if ($profileText) { $parts += $profileText }
    # The comma keeps PowerShell from unrolling the byte array into the pipeline.
    return , $utf8.GetBytes((@($parts | ForEach-Object { $_.Trim() }) -join "`n`n") + "`n")
}

# --- Targets ---------------------------------------------------------------
$userHome = if ($HomeRoot) { $HomeRoot } else { [Environment]::GetFolderPath('UserProfile') }
function Get-TargetRoot {
    # Harness environment variables apply only to real installs; -HomeRoot keeps test runs inside their temporary home.
    param([hashtable] $Layout)
    $fromEnvironment = if ($Layout.EnvVar -and -not $HomeRoot) { [Environment]::GetEnvironmentVariable($Layout.EnvVar) }
    $root = if ($fromEnvironment) { $fromEnvironment } else { Join-Path $userHome $Layout.Default }
    return [IO.Path]::GetFullPath($root)
}

$skillFiles = [ordered]@{}
foreach ($path in $skillSources.Keys) { $skillFiles[$path] = $skillSources[$path] }

$instructionsBytes = Get-InstructionsBytes
$profileValue = if ($ProfileName) { $ProfileName } else { $null }

# Shared mode suits machines such as Omarchy that link every harness's instructions file to ~/.agents/AGENTS.md.
$agentsFiles = [ordered]@{}
if ($SharedInstructions) { $agentsFiles['AGENTS.md'] = $instructionsBytes }
foreach ($path in $skillFiles.Keys) { $agentsFiles[$path] = $skillFiles[$path] }
$targets = @([pscustomobject]@{
    Name = 'agents'; Root = [IO.Path]::GetFullPath((Join-Path $userHome '.agents')); Files = $agentsFiles
    Profile = $(if ($SharedInstructions) { $profileValue } else { $null }); Instructions = 'AGENTS.md'
})
foreach ($name in $selectedHarnesses) {
    $layout = $harnessLayouts[$name]
    $root = Get-TargetRoot $layout
    $files = [ordered]@{}
    if (-not $SharedInstructions) {
        $instructionsPath = Join-Path $root $layout.Instructions
        $existing = Get-Item -LiteralPath $instructionsPath -Force -ErrorAction SilentlyContinue
        if ($null -ne $existing -and ($existing.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "$instructionsPath is a link, probably to a shared instructions file such as Omarchy's ~/.agents/AGENTS.md. Install with -SharedInstructions to write that file instead."
        }
        $files[$layout.Instructions] = $instructionsBytes
    }
    if ($layout.CopySkills) { foreach ($path in $skillFiles.Keys) { $files[$path] = $skillFiles[$path] } }
    # A harness with nothing to install and no earlier install is left untouched, so shared mode creates no empty state.
    if ($files.Count -eq 0 -and -not (Test-Path -LiteralPath (Join-Path $root '.agent-standards/state.json'))) { continue }
    $targets += [pscustomobject]@{
        Name = $name; Root = $root; Files = $files
        Profile = $(if ($SharedInstructions) { $null } else { $profileValue }); Instructions = $layout.Instructions
    }
}
$rootOwners = @{}
foreach ($target in $targets) {
    if ($rootOwners.ContainsKey($target.Root)) {
        throw "Targets '$($rootOwners[$target.Root])' and '$($target.Name)' resolve to the same folder: $($target.Root)"
    }
    $rootOwners[$target.Root] = $target.Name
    Assert-NoOverlap $target.Root
    Assert-PlainPath $target.Root (Split-Path -Parent $target.Root)
    if ((Test-Path -LiteralPath $target.Root) -and -not (Test-Path -LiteralPath $target.Root -PathType Container)) {
        throw "Target is not a directory: $($target.Root)"
    }
}

# --- Adoption --------------------------------------------------------------
$adoption = @{}
if ($AdoptionFile) {
    Assert-PlainPath $AdoptionFile (Split-Path -Parent $AdoptionFile)
    $document = Read-Json $AdoptionFile
    foreach ($entry in @($document.files)) {
        $owner = @($targets | Where-Object { $entry.PSObject.Properties['target'] -and $_.Name -ceq $entry.target })
        if (-not (Test-HashEntry $entry) -or $owner.Count -ne 1 -or -not $owner[0].Files.Contains($entry.path) -or
            $adoption.ContainsKey("$($entry.target)|$($entry.path)")) {
            throw "Invalid inventory '$AdoptionFile': each entry needs a selected target, one of its managed paths and a SHA-256 value."
        }
        $adoption["$($entry.target)|$($entry.path)"] = $entry.sha256.ToLowerInvariant()
    }
}

# --- Plan ------------------------------------------------------------------
function Get-TargetPlan {
    param($Target)
    $targetBoundary = Split-Path -Parent $Target.Root
    $statePath = Join-Path $Target.Root '.agent-standards/state.json'
    Assert-PlainPath $statePath $targetBoundary
    $hasState = Test-Path -LiteralPath $statePath -PathType Leaf
    if ((Test-Path -LiteralPath $statePath) -and -not $hasState) {
        throw "State path is not a file: $statePath"
    }
    $baseline = @{}
    $legacyState = $false
    if ($hasState) {
        $state = Read-Json $statePath
        $version = if ($state.PSObject.Properties['version']) { $state.version } else { $null }
        if ($version -eq 2) {
            if (-not $state.PSObject.Properties['target'] -or $state.target -cne $Target.Name) {
                throw "State at '$statePath' belongs to another target; expected '$($Target.Name)'."
            }
        }
        elseif ($version -eq 1 -and $legacyInitialPaths.ContainsKey($Target.Name)) {
            $legacyPaths = @($state.files | ForEach-Object { $_.path })
            $missing = @($legacyInitialPaths[$Target.Name] | Where-Object { $_ -cnotin $legacyPaths })
            if ($missing.Count -gt 0 -or -not $state.PSObject.Properties['overlayRequired'] -or $state.overlayRequired -isnot [bool]) {
                throw "Unsupported or incomplete installer state at '$statePath'; restore the known baseline before continuing."
            }
            $legacyState = $true
        }
        else {
            throw "Unsupported or incomplete installer state at '$statePath'; restore the known baseline before continuing."
        }
        foreach ($entry in @($state.files)) {
            # State may also list files no longer managed here, so they can be removed: retired skill files, or an
            # instructions file left behind by a switch to -SharedInstructions.
            $retirable = (Test-HashEntry $entry) -and ($entry.path -cmatch '^skills(/(?!\.\.?(/|$))[A-Za-z0-9._-]+)+$' -or $entry.path -ceq $Target.Instructions)
            if (-not (Test-HashEntry $entry) -or (-not $Target.Files.Contains($entry.path) -and -not $retirable) -or
                $baseline.ContainsKey($entry.path)) {
                throw "Invalid inventory '$statePath': expected unique managed paths and SHA-256 values."
            }
            $baseline[$entry.path] = $entry.sha256.ToLowerInvariant()
        }
        if ($AdoptionFile -and @($adoption.Keys | Where-Object { $_.StartsWith("$($Target.Name)|") }).Count -gt 0) {
            throw "-AdoptionFile is only for initial adoption, never for overriding a baseline ($($Target.Name))."
        }
    }

    $entries = @(foreach ($relativePath in $Target.Files.Keys) {
        # A string value is a source file path; anything else is composed content.
        $value = $Target.Files[$relativePath]
        if ($value -is [string]) {
            Assert-PlainPath $value $sourceRoot
            $desiredBytes = [IO.File]::ReadAllBytes($value)
        }
        else { $desiredBytes = [byte[]]$value }
        $installedPath = Join-Path $Target.Root $relativePath
        Assert-PlainPath $installedPath $targetBoundary
        $desiredHash = Get-ContentHash $desiredBytes
        $exists = Test-Path -LiteralPath $installedPath -PathType Leaf
        if ((Test-Path -LiteralPath $installedPath) -and -not $exists) {
            throw "Managed destination is not a file: $installedPath"
        }
        $currentHash = if ($exists) { Get-ContentHash ([IO.File]::ReadAllBytes($installedPath)) } else { $null }
        $adoptionKey = "$($Target.Name)|$relativePath"
        if ($baseline.ContainsKey($relativePath)) {
            if ($currentHash -ne $baseline[$relativePath]) {
                throw "Installed drift at '$installedPath'; no files changed. Compare with the baseline and reconcile explicitly at source."
            }
        }
        elseif ($exists) {
            if ($hasState) {
                throw "Newly managed destination '$installedPath' already exists; no files changed. Preserve it outside the managed path and reconcile explicitly at source before retrying."
            }
            if (-not $adoption.ContainsKey($adoptionKey) -or $adoption[$adoptionKey] -ne $currentHash) {
                throw "Unowned installed file '$installedPath'; explicit reviewed SHA-256 adoption required. No files changed."
            }
        }
        elseif ($adoption.ContainsKey($adoptionKey)) {
            throw "Adoption expected an existing file at '$installedPath'; no files changed."
        }
        $action = if (-not $exists) { 'Create' } elseif ($currentHash -ne $desiredHash) { 'Update' } else { 'Unchanged' }
        if (-not $hasState -and $exists) { $action = 'AdoptAnd' + $action }
        [pscustomobject]@{
            Target = $Target.Name; Path = $relativePath; Action = $action
            CurrentHash = $currentHash; DesiredHash = $desiredHash; Destination = $installedPath; Bytes = $desiredBytes; Backup = $null
        }
    })

    # Owned files no longer managed here are removed: a deleted or renamed skill, or skills from a version 1 install that now live in ~/.agents.
    $retiredPaths = @($baseline.Keys | Where-Object { -not $Target.Files.Contains($_) })
    [Array]::Sort($retiredPaths, [StringComparer]::Ordinal)
    $entries += @(foreach ($relativePath in $retiredPaths) {
        $installedPath = Join-Path $Target.Root $relativePath
        Assert-PlainPath $installedPath $targetBoundary
        $exists = Test-Path -LiteralPath $installedPath -PathType Leaf
        if ((Test-Path -LiteralPath $installedPath) -and -not $exists) {
            throw "Retired destination is not a file: $installedPath"
        }
        $currentHash = if ($exists) { Get-ContentHash ([IO.File]::ReadAllBytes($installedPath)) } else { $null }
        $backup = $null
        if ($exists -and $currentHash -ne $baseline[$relativePath]) {
            # A version 1 skill copy is leaving for ~/.agents, so refusing would block the move forever. Keep the edit in a backup instead.
            if (-not $legacyState) {
                throw "Installed drift at retired '$installedPath'; no files changed. Preserve your edits outside the managed path, then delete the file before retrying."
            }
            $backup = Join-Path $backupRoot "$($Target.Name)/$relativePath"
            Assert-PlainPath $backup $userHome
            if (Test-Path -LiteralPath $backup) { throw "Backup destination already exists: $backup" }
        }
        $action = if (-not $exists) { 'AlreadyRemoved' } elseif ($backup) { 'BackupAndRemove' } else { 'Remove' }
        [pscustomobject]@{
            Target = $Target.Name; Path = $relativePath; Action = $action
            CurrentHash = $currentHash; DesiredHash = $null; Destination = $installedPath; Bytes = $null; Backup = $backup
        }
    })

    $stateEntries = @($entries | Where-Object { $null -ne $_.DesiredHash } | ForEach-Object { [ordered]@{ path = $_.Path; sha256 = $_.DesiredHash } })
    $stateText = ([ordered]@{ version = 2; target = $Target.Name; profile = $Target.Profile; files = $stateEntries } | ConvertTo-Json -Depth 5) + "`n"
    $stateBytes = $utf8.GetBytes($stateText)
    return [pscustomobject]@{
        Target = $Target
        Entries = $entries
        StatePath = $statePath
        StateBytes = $stateBytes
        StateChanged = -not $hasState -or (Get-ContentHash ([IO.File]::ReadAllBytes($statePath))) -ne (Get-ContentHash $stateBytes)
    }
}

# Plan every target before writing any, so a refusal anywhere leaves every target untouched.
$backupRoot = Join-Path $userHome ('.agent-standards-backup/' + [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ'))
$plans = @(foreach ($target in $targets) { Get-TargetPlan $target })

# --- Apply -----------------------------------------------------------------
if ($Apply) {
    foreach ($entry in @($plans | ForEach-Object { $_.Entries })) {
        $owner = $targets | Where-Object Name -ceq $entry.Target
        Assert-PlainPath $entry.Destination (Split-Path -Parent $owner.Root)
        $presentHash = if (Test-Path -LiteralPath $entry.Destination -PathType Leaf) {
            Get-ContentHash ([IO.File]::ReadAllBytes($entry.Destination))
        } else { $null }
        if ($presentHash -ne $entry.CurrentHash) {
            throw "Destination changed during planning: $($entry.Destination). No files changed."
        }
    }
    foreach ($plan in $plans) {
        foreach ($entry in $plan.Entries) {
            if ($null -eq $entry.DesiredHash) {
                if ($null -ne $entry.CurrentHash) {
                    if ($entry.Backup) {
                        [IO.Directory]::CreateDirectory((Split-Path -Parent $entry.Backup)) | Out-Null
                        [IO.File]::Copy($entry.Destination, $entry.Backup)
                    }
                    [IO.File]::Delete($entry.Destination)
                    Remove-EmptySkillFolders $plan.Target.Root (Split-Path -Parent $entry.Destination)
                }
            }
            elseif ($entry.CurrentHash -ne $entry.DesiredHash) {
                [IO.Directory]::CreateDirectory((Split-Path -Parent $entry.Destination)) | Out-Null
                [IO.File]::WriteAllBytes($entry.Destination, $entry.Bytes)
            }
        }
        if ($plan.StateChanged) {
            [IO.Directory]::CreateDirectory((Split-Path -Parent $plan.StatePath)) | Out-Null
            [IO.File]::WriteAllBytes($plan.StatePath, $plan.StateBytes)
        }
    }
}

$plans | ForEach-Object { $_.Entries } | Select-Object Target, Path, Action, CurrentHash, DesiredHash, Backup
[pscustomobject]@{
    Mode = if ($Apply) { 'Applied' } else { 'DryRun' }
    Harnesses = $selectedHarnesses -join ','
    Targets = @($plans | ForEach-Object { "$($_.Target.Name)=$($_.Target.Root)" }) -join '; '
    StateChanged = [bool]@($plans | Where-Object StateChanged).Count
    Profile = if ($ProfileName) { $ProfileName } else { 'None' }
}
