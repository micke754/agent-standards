#Requires -Version 7.0
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repositoryRoot = Split-Path -Parent $PSScriptRoot
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('agent-standards-tests-' + [guid]::NewGuid().ToString('N'))
$fixtureRoot = Join-Path $testRoot 'checkout'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$checks = New-Object 'System.Collections.Generic.List[string]'

function Assert-True {
    param([bool] $Condition, [string] $Message)
    if (-not $Condition) { throw $Message }
}

function Set-FixtureText {
    param([string] $Path, [string] $Text)
    [IO.Directory]::CreateDirectory((Split-Path -Parent $Path)) | Out-Null
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}

function Get-Snapshot {
    param([string] $Root)
    if (-not (Test-Path -LiteralPath $Root)) { return '' }
    $entries = @(Get-ChildItem -LiteralPath $Root -Force -Recurse | Sort-Object FullName | ForEach-Object {
        [ordered]@{
            path = $_.FullName.Substring($Root.Length)
            hash = if ($_.PSIsContainer) { 'dir' } else { (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash }
            written = $_.LastWriteTimeUtc.Ticks
        }
    })
    return ConvertTo-Json -InputObject $entries -Depth 4 -Compress
}

function Assert-Refused {
    param([scriptblock] $Operation, [string] $Expected, [string] $Root)
    $before = Get-Snapshot $Root
    $failure = $null
    try { & $Operation | Out-Null } catch { $failure = $_.Exception.Message }
    Assert-True ($null -ne $failure -and $failure -like "*$Expected*") "Expected refusal '$Expected'; received '$failure'."
    Assert-True ((Get-Snapshot $Root) -ceq $before) "A refused operation modified '$Root'."
    $checks.Add("Refused without writes: $Expected")
}

function Get-Sha {
    param([string] $Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-Actions {
    param($Output, [string] $Target, [string] $Action)
    return @($Output | Where-Object { $_.PSObject.Properties['Action'] -and $_.Target -eq $Target -and $_.Action -eq $Action })
}

[IO.Directory]::CreateDirectory($fixtureRoot) | Out-Null
Copy-Item -LiteralPath (Join-Path $repositoryRoot 'src') -Destination $fixtureRoot -Recurse
$installer = Join-Path $fixtureRoot 'src/Install-AgentStandards.ps1'
$portableRoot = Join-Path $fixtureRoot 'src/portable'

# Every catalog file installs flat to skills/<skill>/<file>.
$expectedSkills = @{}
foreach ($sourceFile in Get-ChildItem -LiteralPath (Join-Path $portableRoot 'skills') -File -Recurse) {
    $sourceRelativePath = $sourceFile.FullName.Substring($portableRoot.Length + 1).Replace('\', '/')
    $installedRelativePath = $sourceRelativePath -creplace '^skills/(engineering|productivity)/', 'skills/'
    Assert-True (-not $expectedSkills.ContainsKey($installedRelativePath)) "Duplicate installed path '$installedRelativePath'."
    $expectedSkills[$installedRelativePath] = $sourceFile.FullName
}
$expectedSkillPaths = @($expectedSkills.Keys | Sort-Object)

$profileText = [IO.File]::ReadAllText((Join-Path $fixtureRoot 'src/profiles/work.md'))

$sharedText = [IO.File]::ReadAllText((Join-Path $portableRoot 'AGENTS.md')).Trim()
$unslopBody = [IO.File]::ReadAllText((Join-Path $portableRoot 'skills/productivity/unslop/SKILL.md')) -replace '\A---\r?\n[\s\S]*?\r?\n---\r?\n', ''
Assert-True ($sharedText -cmatch '(?m)^## Work routing') 'Shared standards lack the work-routing section.'

$instructionFiles = [ordered]@{
    codex = '.codex/AGENTS.md'
    copilot = '.copilot/copilot-instructions.md'
    claude = '.claude/CLAUDE.md'
    pi = '.pi/agent/AGENTS.md'
}

# --- Clean install of every harness ----------------------------------------
$homeRoot = Join-Path $testRoot 'home'
$preview = @(& $installer -Harness All -HomeRoot $homeRoot -Profile work)
Assert-True (-not (Test-Path -LiteralPath $homeRoot)) 'Dry run created the home folder.'
Assert-True ($preview[-1].Mode -eq 'DryRun') 'Default mode is not a dry run.'
Assert-True ((Get-Actions $preview 'agents' 'Create').Count -eq $expectedSkillPaths.Count) 'Dry run did not plan every shared skill file.'
Assert-True ((Get-Actions $preview 'claude' 'Create').Count -eq ($expectedSkillPaths.Count + 1)) 'Dry run did not plan the Claude copy and instructions.'
$checks.Add('Clean dry run plans every target and writes nothing')

& $installer -Harness All -HomeRoot $homeRoot -Profile work -Apply | Out-Null
$expectedInstructions = $null
foreach ($harness in $instructionFiles.Keys) {
    $installed = [IO.File]::ReadAllText((Join-Path $homeRoot $instructionFiles[$harness]))
    Assert-True ($installed.StartsWith($sharedText + "`n`n## Writing rules`n")) "$harness instructions do not start with the shared standards, then the writing rules."
    Assert-True ($installed.Contains($unslopBody.Trim().Substring($unslopBody.Trim().IndexOf('3. ')))) "$harness instructions lack the unslop rules."
    Assert-True ($installed -cmatch '(?m)^### Unslop$') "$harness instructions lack the unslop heading."
    Assert-True ($installed.EndsWith($profileText.Trim() + "`n")) "$harness instructions do not end with the profile."
    if ($null -eq $expectedInstructions) { $expectedInstructions = $installed }
    Assert-True ($installed -ceq $expectedInstructions) "$harness instructions differ from the other harnesses."
}
$checks.Add('Every harness gets the same shared standards, unslop rules and profile, in that order')

foreach ($root in '.agents', '.claude') {
    foreach ($relativePath in $expectedSkillPaths) {
        $installedPath = Join-Path $homeRoot "$root/$relativePath"
        Assert-True ((Get-Sha $installedPath) -ceq (Get-Sha $expectedSkills[$relativePath])) "$root changed '$relativePath'."
    }
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $homeRoot "$root/skills/engineering"))) "Engineering category leaked into $root."
}
foreach ($root in '.codex', '.copilot', '.pi/agent') {
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $homeRoot "$root/skills"))) "$root received a skills copy."
}
$agentsFiles = @(Get-ChildItem -LiteralPath (Join-Path $homeRoot '.agents') -Recurse -File -Force)
Assert-True ($agentsFiles.Count -eq ($expectedSkillPaths.Count + 1)) 'Shared skills target wrote unlisted files.'
$checks.Add('Skills install byte-for-byte to ~/.agents and the Claude copy only, with flat paths')

foreach ($target in @{ agents = '.agents'; codex = '.codex'; copilot = '.copilot'; claude = '.claude'; pi = '.pi/agent' }.GetEnumerator()) {
    $targetRoot = Join-Path $homeRoot $target.Value
    $state = [IO.File]::ReadAllText((Join-Path $targetRoot '.agent-standards/state.json')) | ConvertFrom-Json
    Assert-True ($state.version -eq 2 -and $state.target -ceq $target.Key) "State at $($target.Value) has the wrong version or target."
    foreach ($entry in $state.files) {
        Assert-True ($entry.sha256 -ceq (Get-Sha (Join-Path $targetRoot $entry.path))) "Baseline hash differs at '$($target.Value)/$($entry.path)'."
    }
}
$checks.Add('Each target records a version 2 baseline that matches its installed bytes')

# --- Catalog checks ----------------------------------------------------------
foreach ($relativePath in @($expectedSkillPaths | Where-Object { $_ -like '*/agents/openai.yaml' })) {
    $skillRoot = Split-Path -Parent (Split-Path -Parent $expectedSkills[$relativePath])
    $manualOnly = [IO.File]::ReadAllText($expectedSkills[$relativePath]) -match 'allow_implicit_invocation:\s*false'
    $frontmatter = [regex]::Match([IO.File]::ReadAllText((Join-Path $skillRoot 'SKILL.md')), '\A---\r?\n[\s\S]*?\r?\n---').Value
    Assert-True ($manualOnly -eq ($frontmatter -match '(?m)^disable-model-invocation:\s*true\s*$')) "Invocation policy differs between harnesses at '$relativePath'."
}
$checks.Add('Codex implicit-invocation policy matches disable-model-invocation for every skill')

$beforeRepeat = Get-Snapshot $homeRoot
$repeat = @(& $installer -Harness All -HomeRoot $homeRoot -Profile work -Apply)
Assert-True (-not $repeat[-1].StateChanged) 'Idempotent apply rewrote state.'
Assert-True ((Get-Snapshot $homeRoot) -ceq $beforeRepeat) 'Idempotent apply changed bytes or timestamps.'
$checks.Add('Repeated apply preserves all bytes and timestamps')

$policySkill = Join-Path $portableRoot 'skills/productivity/handoff/SKILL.md'
$policyOriginal = [IO.File]::ReadAllText($policySkill)
Set-FixtureText $policySkill ($policyOriginal -replace '(?m)^disable-model-invocation:\s*true\s*\r?\n', '')
Assert-Refused { & $installer -Harness All -HomeRoot $homeRoot -Profile work -Apply } 'invocation policy differs' $homeRoot
Set-FixtureText $policySkill $policyOriginal

# --- Catalog evolution -------------------------------------------------------
$domainSource = Join-Path $portableRoot 'skills/engineering/domain-modeling/SKILL.md'
$domainOriginal = [IO.File]::ReadAllText($domainSource)
Set-FixtureText $domainSource ($domainOriginal + "`nSource evolution.`n")
$addedResource = Join-Path $portableRoot 'skills/engineering/domain-modeling/notes.md'
$addedSkill = Join-Path $portableRoot 'skills/productivity/added-skill/SKILL.md'
$addedSkillText = "---`nname: added-skill`ndescription: Added to the catalog.`n---`n"
Set-FixtureText $addedResource 'New resource'
Set-FixtureText $addedSkill $addedSkillText
$unmanagedPaths = @('.codex/config.toml', '.codex/sessions/keep.json', '.agents/skills/domain-modeling/personal.txt', '.agents/.agent-standards/keep.txt', '.claude/settings.json')
foreach ($unmanagedPath in $unmanagedPaths) { Set-FixtureText (Join-Path $homeRoot $unmanagedPath) 'Unmanaged content' }
$unmanagedBefore = $unmanagedPaths | ForEach-Object { Get-Sha (Join-Path $homeRoot $_) }
& $installer -Harness All -HomeRoot $homeRoot -Profile work -Apply | Out-Null
foreach ($root in '.agents', '.claude') {
    Assert-True ([IO.File]::ReadAllText((Join-Path $homeRoot "$root/skills/domain-modeling/SKILL.md")) -ceq [IO.File]::ReadAllText($domainSource)) "Source failed to converge in $root."
    Assert-True ([IO.File]::ReadAllText((Join-Path $homeRoot "$root/skills/domain-modeling/notes.md")) -ceq 'New resource') "A new resource was not discovered in $root."
    Assert-True (Test-Path -LiteralPath (Join-Path $homeRoot "$root/skills/added-skill/SKILL.md") -PathType Leaf) "A new skill was not discovered in $root."
}
$unmanagedAfter = $unmanagedPaths | ForEach-Object { Get-Sha (Join-Path $homeRoot $_) }
Assert-True (($unmanagedBefore -join ',') -ceq ($unmanagedAfter -join ',')) 'Unmanaged files changed.'
$checks.Add('New skills and resources reach every skills target; unmanaged files stay untouched')

$strayCases = [ordered]@{
    'skills/domain-modeling/SKILL.md' = 'outside a skills/<category>/<skill>/ folder'
    'skills/stray.md' = 'outside a skills/<category>/<skill>/ folder'
    'skills/engineering/added-skill/SKILL.md' = 'skill names must be unique'
    'skills/engineering/no-skill-file/README.md' = 'has no SKILL.md'
}
foreach ($strayPath in $strayCases.Keys) {
    $strayFull = Join-Path $portableRoot $strayPath
    Set-FixtureText $strayFull 'Stray'
    Assert-Refused { & $installer -Harness All -HomeRoot $homeRoot -Profile work -Apply } $strayCases[$strayPath] $homeRoot
    [IO.File]::Delete($strayFull)
    $strayFolder = Split-Path -Parent $strayFull
    if (@(Get-ChildItem -LiteralPath $strayFolder -Force).Count -eq 0) { [IO.Directory]::Delete($strayFolder) }
}

[IO.File]::Delete($addedResource)
[IO.File]::Delete($addedSkill)
[IO.Directory]::Delete((Split-Path -Parent $addedSkill))
$retirePreview = @(& $installer -Harness All -HomeRoot $homeRoot -Profile work)
Assert-True ((Get-Actions $retirePreview 'agents' 'Remove').Count -eq 2 -and (Get-Actions $retirePreview 'claude' 'Remove').Count -eq 2) 'Preview did not list retired files in every skills target.'
Assert-True (Test-Path -LiteralPath (Join-Path $homeRoot '.agents/skills/added-skill/SKILL.md')) 'Preview removed a file.'
Set-FixtureText (Join-Path $homeRoot '.claude/skills/added-skill/SKILL.md') 'Edited by hand'
Assert-Refused { & $installer -Harness All -HomeRoot $homeRoot -Profile work -Apply } 'Installed drift at retired' $homeRoot
Set-FixtureText (Join-Path $homeRoot '.claude/skills/added-skill/SKILL.md') $addedSkillText
Set-FixtureText (Join-Path $homeRoot '.agents/skills/added-skill/keep.txt') 'Unmanaged content'
& $installer -Harness All -HomeRoot $homeRoot -Profile work -Apply | Out-Null
Assert-True (-not (Test-Path -LiteralPath (Join-Path $homeRoot '.agents/skills/domain-modeling/notes.md'))) 'Retired resource was not removed.'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $homeRoot '.agents/skills/added-skill/SKILL.md'))) 'Retired skill was not removed.'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $homeRoot '.claude/skills/added-skill'))) 'Empty retired skill folder was not removed.'
Assert-True (Test-Path -LiteralPath (Join-Path $homeRoot '.agents/skills/added-skill/keep.txt')) 'Removal deleted an unmanaged file.'
Assert-True (Test-Path -LiteralPath (Join-Path $homeRoot '.agents/skills/domain-modeling/personal.txt')) 'Removal deleted an unmanaged file.'
[IO.File]::Delete((Join-Path $homeRoot '.agents/skills/added-skill/keep.txt'))
[IO.Directory]::Delete((Join-Path $homeRoot '.agents/skills/added-skill'))
$checks.Add('Owned files removed from the catalog are deleted everywhere, drifted ones refuse, unmanaged files stay')

# --- Drift ------------------------------------------------------------------
Set-FixtureText $domainSource ($domainOriginal + "`nAnother source evolution.`n")
$driftCases = @('.agents/skills/wayfinder/agents/openai.yaml', '.claude/skills/tdd/SKILL.md', '.pi/agent/AGENTS.md', '.copilot/copilot-instructions.md')
foreach ($driftPath in $driftCases) {
    $full = Join-Path $homeRoot $driftPath
    $original = [IO.File]::ReadAllBytes($full)
    Set-FixtureText $full 'Independent edit'
    Assert-Refused { & $installer -Harness All -HomeRoot $homeRoot -Profile work -Apply } 'Installed drift' $homeRoot
    [IO.File]::Delete($full)
    Assert-Refused { & $installer -Harness All -HomeRoot $homeRoot -Profile work -Apply } 'Installed drift' $homeRoot
    [IO.File]::WriteAllBytes($full, $original)
}
& $installer -Harness All -HomeRoot $homeRoot -Profile work -Apply | Out-Null
$checks.Add('Edited or deleted installed files in any target refuse the whole run')

# --- Profiles ---------------------------------------------------------------
Assert-Refused { & $installer -HomeRoot $homeRoot -Profile absent -Apply } "Unknown profile 'absent'. Available: work" $homeRoot
Assert-Refused { & $installer -HomeRoot $homeRoot -Profile '../portable/AGENTS' -Apply } 'Unknown profile' $homeRoot
Set-FixtureText (Join-Path $fixtureRoot 'src/profiles/empty.md') "  `n"
Assert-Refused { & $installer -HomeRoot $homeRoot -Profile empty -Apply } 'must not be empty' $homeRoot
[IO.File]::Delete((Join-Path $fixtureRoot 'src/profiles/empty.md'))
$switchPreview = @(& $installer -Harness All -HomeRoot $homeRoot)
Assert-True ((Get-Actions $switchPreview 'codex' 'Update').Count -eq 1 -and (Get-Actions $switchPreview 'claude' 'Update').Count -eq 1) 'Dropping the profile was not disclosed as an instructions update.'
Assert-True ((Get-Actions $switchPreview 'agents' 'Unchanged').Count -eq $expectedSkillPaths.Count) 'Dropping the profile changed shared skills.'
$checks.Add('Changing or dropping a profile shows as an instructions update in preview')

$noProfileHome = Join-Path $testRoot 'no-profile'
$noProfileRun = @(& $installer -HomeRoot $noProfileHome -Apply)
Assert-True ($noProfileRun[-1].Profile -eq 'None') 'Missing profile was not reported.'
Assert-True (-not ([IO.File]::ReadAllText((Join-Path $noProfileHome '.codex/AGENTS.md')).Contains($profileText.Trim()))) 'Install without a profile contains profile text.'
Assert-True ((([IO.File]::ReadAllText((Join-Path $noProfileHome '.codex/.agent-standards/state.json')) | ConvertFrom-Json).profile) -eq $null) 'State records a profile that was not selected.'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $noProfileHome '.claude'))) 'Default harness selection touched Claude.'
Assert-True (Test-Path -LiteralPath (Join-Path $noProfileHome '.agents/skills/tdd/SKILL.md')) 'Default harness selection skipped shared skills.'
$checks.Add('Default run installs Codex plus shared skills without a profile')

Push-Location $testRoot
try {
    Assert-True ([Environment]::CurrentDirectory -ne $testRoot) 'Test needs the process directory to differ from the PowerShell location.'
    & $installer -HomeRoot 'relative-home' -Profile work -Apply | Out-Null
}
finally { Pop-Location }
Assert-True (Test-Path -LiteralPath (Join-Path $testRoot 'relative-home/.codex/AGENTS.md') -PathType Leaf) 'Relative paths did not resolve against the PowerShell location.'
$checks.Add('Relative paths resolve against the PowerShell location, not the process directory')

# --- Shared instructions ------------------------------------------------------
# Omarchy keeps one instructions file at ~/.agents/AGENTS.md and links each harness's file to it.
$omarchyHome = Join-Path $testRoot 'omarchy'
$omarchyHeader = "<!-- Your instructions for every coding agent. -->`n"
Set-FixtureText (Join-Path $omarchyHome '.agents/AGENTS.md') $omarchyHeader
[IO.Directory]::CreateDirectory((Join-Path $omarchyHome '.copilot')) | Out-Null
[IO.Directory]::CreateDirectory((Join-Path $omarchyHome '.codex')) | Out-Null
$copilotLink = Join-Path $omarchyHome '.copilot/copilot-instructions.md'
New-Item -ItemType SymbolicLink -Path $copilotLink -Target (Join-Path $omarchyHome '.agents/AGENTS.md') | Out-Null
Assert-Refused { & $installer -Harness All -HomeRoot $omarchyHome -Profile work -Apply } 'Install with -SharedInstructions' $omarchyHome
Assert-Refused { & $installer -Harness All -HomeRoot $omarchyHome -Profile work -SharedInstructions -Apply } 'Unowned installed file' $omarchyHome
$sharedAdoption = Join-Path $testRoot 'private/shared-adoption.json'
Set-FixtureText $sharedAdoption (ConvertTo-Json -InputObject @{ files = @(@{ target = 'agents'; path = 'AGENTS.md'; sha256 = Get-Sha (Join-Path $omarchyHome '.agents/AGENTS.md') }) } -Depth 4)
& $installer -Harness All -HomeRoot $omarchyHome -Profile work -SharedInstructions -AdoptionFile $sharedAdoption -Apply | Out-Null
Assert-True ([IO.File]::ReadAllText((Join-Path $omarchyHome '.agents/AGENTS.md')) -ceq $expectedInstructions) 'Shared mode did not write the standard instructions to ~/.agents/AGENTS.md.'
Assert-True (((Get-Item -LiteralPath $copilotLink -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -and [IO.File]::ReadAllText($copilotLink) -ceq $expectedInstructions) 'Shared mode replaced the harness link instead of the file it points to.'
Assert-True (Test-Path -LiteralPath (Join-Path $omarchyHome '.claude/skills/tdd/SKILL.md') -PathType Leaf) 'Shared mode skipped the Claude skills copy.'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $omarchyHome '.claude/CLAUDE.md'))) 'Shared mode wrote a Claude instructions file.'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $omarchyHome '.codex/.agent-standards'))) 'Shared mode created state for a harness with nothing to install.'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $omarchyHome '.pi'))) 'Shared mode created a Pi folder.'
$sharedAgain = @(& $installer -Harness All -HomeRoot $omarchyHome -Profile work -SharedInstructions)
Assert-True (@($sharedAgain | Where-Object { $_.PSObject.Properties['Action'] -and $_.Action -ne 'Unchanged' }).Count -eq 0) 'Shared mode is not idempotent.'
$checks.Add('Shared mode writes ~/.agents/AGENTS.md, leaves harness links alone, copies skills for Claude and creates nothing else')

$switchHome = Join-Path $testRoot 'switch'
& $installer -Harness All -HomeRoot $switchHome -Profile work -Apply | Out-Null
$switchPreview = @(& $installer -Harness All -HomeRoot $switchHome -Profile work -SharedInstructions)
foreach ($harness in $instructionFiles.Keys) {
    Assert-True ((Get-Actions $switchPreview $harness 'Remove').Count -eq 1) "Switching to shared mode did not retire the $harness instructions."
}
Assert-True ((Get-Actions $switchPreview 'agents' 'Create').Count -eq 1) 'Switching to shared mode did not plan ~/.agents/AGENTS.md.'
$piInstructions = Join-Path $switchHome '.pi/agent/AGENTS.md'
$piOriginal = [IO.File]::ReadAllBytes($piInstructions)
Set-FixtureText $piInstructions 'Edited by hand'
Assert-Refused { & $installer -Harness All -HomeRoot $switchHome -Profile work -SharedInstructions -Apply } 'Installed drift at retired' $switchHome
[IO.File]::WriteAllBytes($piInstructions, $piOriginal)
& $installer -Harness All -HomeRoot $switchHome -Profile work -SharedInstructions -Apply | Out-Null
foreach ($harness in $instructionFiles.Keys) {
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $switchHome $instructionFiles[$harness]))) "Switching to shared mode left the $harness instructions."
}
Assert-True ([IO.File]::ReadAllText((Join-Path $switchHome '.agents/AGENTS.md')) -ceq $expectedInstructions) 'Switching to shared mode did not write ~/.agents/AGENTS.md.'
$switchAgain = @(& $installer -Harness All -HomeRoot $switchHome -Profile work -SharedInstructions)
Assert-True (@($switchAgain | Where-Object { $_.PSObject.Properties['Action'] -and $_.Action -ne 'Unchanged' }).Count -eq 0) 'Switching to shared mode is not idempotent.'
$checks.Add('Switching to shared mode retires per-harness instructions, refusing edited ones')

# --- Adoption ---------------------------------------------------------------
$adoptHome = Join-Path $testRoot 'adoption'
$adoptPath = Join-Path $adoptHome '.claude/CLAUDE.md'
Set-FixtureText $adoptPath "# My existing Claude instructions`n"
Assert-Refused { & $installer -Harness Claude -HomeRoot $adoptHome -Profile work -Apply } 'Unowned installed file' $adoptHome
$adoptionPath = Join-Path $testRoot 'private/adoption.json'
$adoptionEntry = [ordered]@{ target = 'claude'; path = 'CLAUDE.md'; sha256 = ('0' * 64) }
Set-FixtureText $adoptionPath (ConvertTo-Json -InputObject @{ files = @($adoptionEntry) } -Depth 4)
Assert-Refused { & $installer -Harness Claude -HomeRoot $adoptHome -Profile work -AdoptionFile $adoptionPath -Apply } 'Unowned installed file' $adoptHome
$adoptionEntry.sha256 = Get-Sha $adoptPath
Set-FixtureText $adoptionPath (ConvertTo-Json -InputObject @{ files = @($adoptionEntry) } -Depth 4)
$beforeAdoptionPreview = Get-Snapshot $adoptHome
$adoptionPreview = @(& $installer -Harness Claude -HomeRoot $adoptHome -Profile work -AdoptionFile $adoptionPath)
Assert-True ((Get-Snapshot $adoptHome) -ceq $beforeAdoptionPreview) 'Adoption preview wrote files.'
Assert-True ((Get-Actions $adoptionPreview 'claude' 'AdoptAndUpdate').Count -eq 1) 'Adoption did not disclose replacement.'
& $installer -Harness Claude -HomeRoot $adoptHome -Profile work -AdoptionFile $adoptionPath -Apply | Out-Null
Assert-True ([IO.File]::ReadAllText($adoptPath).StartsWith($sharedText)) 'Reviewed adoption failed.'
Assert-Refused { & $installer -Harness Claude -HomeRoot $adoptHome -Profile work -AdoptionFile $adoptionPath -Apply } 'only for initial adoption' $adoptHome
$checks.Add('Initial adoption requires reviewed hashes per target, discloses replacement and defaults to read-only')

$blankHome = Join-Path $testRoot 'blank'
$invalidAdoption = Join-Path $testRoot 'private/invalid-adoption.json'
foreach ($invalidEntry in @(
    @{ target = 'codex'; path = 'config.toml'; sha256 = ('0' * 64) }
    @{ path = 'AGENTS.md'; sha256 = ('0' * 64) }
    @{ target = 'claude'; path = 'CLAUDE.md'; sha256 = ('0' * 64) }
)) {
    Set-FixtureText $invalidAdoption (ConvertTo-Json -InputObject @{ files = @($invalidEntry) } -Depth 4)
    Assert-Refused { & $installer -HomeRoot $blankHome -Profile work -AdoptionFile $invalidAdoption -Apply } 'Invalid inventory' $blankHome
}
Set-FixtureText $invalidAdoption (ConvertTo-Json -InputObject @{ files = @(@{ target = 'codex'; path = 'AGENTS.md'; sha256 = ('0' * 64) }) } -Depth 4)
Assert-Refused { & $installer -HomeRoot $blankHome -Profile work -AdoptionFile $invalidAdoption -Apply } 'Adoption expected an existing file' $blankHome

# --- Path safety ------------------------------------------------------------
Assert-Refused { & $installer -HomeRoot $portableRoot -Profile work -Apply } 'must not overlap' $portableRoot
$blockedHome = Join-Path $testRoot 'blocked'
Set-FixtureText (Join-Path $blockedHome '.agents/skills') 'Unknown file blocks a destination directory'
Assert-Refused { & $installer -HomeRoot $blockedHome -Profile work -Apply } 'Parent is not a directory' $blockedHome
$blockedStateHome = Join-Path $testRoot 'blocked-state'
Set-FixtureText (Join-Path $blockedStateHome '.codex/.agent-standards') 'Unknown file blocks installer state'
Assert-Refused { & $installer -HomeRoot $blockedStateHome -Profile work -Apply } 'Parent is not a directory' $blockedStateHome

$linkHome = Join-Path $testRoot 'link'
$linkDestination = Join-Path $testRoot 'link-destination'
[IO.Directory]::CreateDirectory((Join-Path $linkHome '.agents')) | Out-Null
[IO.Directory]::CreateDirectory($linkDestination) | Out-Null
$linkType = if ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop') { 'Junction' } else { 'SymbolicLink' }
New-Item -ItemType $linkType -Path (Join-Path $linkHome '.agents/skills') -Target $linkDestination | Out-Null
Assert-Refused { & $installer -HomeRoot $linkHome -Profile work -Apply } 'Refusing reparse point' $linkHome
Assert-True (@(Get-ChildItem -LiteralPath $linkDestination -Force).Count -eq 0) 'Installer traversed a link.'

$rootLinkHome = Join-Path $testRoot 'root-link'
[IO.Directory]::CreateDirectory($rootLinkHome) | Out-Null
New-Item -ItemType $linkType -Path (Join-Path $rootLinkHome '.claude') -Target $linkDestination | Out-Null
Assert-Refused { & $installer -Harness Claude -HomeRoot $rootLinkHome -Profile work -Apply } 'Refusing reparse point' $rootLinkHome
Assert-True (@(Get-ChildItem -LiteralPath $linkDestination -Force).Count -eq 0) 'Installer wrote through a linked target folder.'

# Links above a target folder, such as macOS /var or a symlinked home, cannot redirect writes inside it.
$realHome = Join-Path $testRoot 'real-home'
[IO.Directory]::CreateDirectory($realHome) | Out-Null
$linkedHome = Join-Path $testRoot 'linked-home'
New-Item -ItemType $linkType -Path $linkedHome -Target $realHome | Out-Null
& $installer -Harness Claude -HomeRoot $linkedHome -Profile work -Apply | Out-Null
Assert-True (Test-Path -LiteralPath (Join-Path $realHome '.claude/CLAUDE.md') -PathType Leaf) 'A home folder reached through a link was refused.'
$checks.Add('Links inside a target refuse; links above the target folder are allowed')

# --- State validation -------------------------------------------------------
$codexState = Join-Path $homeRoot '.codex/.agent-standards/state.json'
$codexStateOriginal = [IO.File]::ReadAllText($codexState)
$wrongTarget = $codexStateOriginal | ConvertFrom-Json
$wrongTarget.target = 'copilot'
Set-FixtureText $codexState (ConvertTo-Json -InputObject $wrongTarget -Depth 5)
Assert-Refused { & $installer -Harness All -HomeRoot $homeRoot -Profile work -Apply } 'belongs to another target' $homeRoot
Set-FixtureText $codexState '{"version":1,"overlayRequired":true,"files":[]}'
Assert-Refused { & $installer -Harness All -HomeRoot $homeRoot -Profile work -Apply } 'Unsupported or incomplete installer state' $homeRoot
$unsafe = $codexStateOriginal | ConvertFrom-Json
$unsafe.files += [pscustomobject]@{ path = 'skills/../config.toml'; sha256 = ('0' * 64) }
Set-FixtureText $codexState (ConvertTo-Json -InputObject $unsafe -Depth 5)
Assert-Refused { & $installer -Harness All -HomeRoot $homeRoot -Profile work -Apply } 'Invalid inventory' $homeRoot
Set-FixtureText $codexState $codexStateOriginal
$finalRun = @(& $installer -Harness All -HomeRoot $homeRoot -Profile work)
Assert-True (@($finalRun | Where-Object { $_.PSObject.Properties['Action'] -and $_.Action -ne 'Unchanged' }).Count -eq 0) 'Restored state did not converge.'
$checks.Add('State must belong to its target, be complete and name only safe paths')

# --- Upgrade from version 1 installs ---------------------------------------
# Version 1 kept skills under ~/.codex or ~/.copilot. Build those baselines directly and check the upgrade moves them to ~/.agents.
function New-LegacyInstall {
    param([string] $Root, [string] $Instructions, [string[]] $SkillPaths)
    $files = @()
    Set-FixtureText (Join-Path $Root $Instructions) "# Old instructions`n"
    $files += [ordered]@{ path = $Instructions; sha256 = Get-Sha (Join-Path $Root $Instructions) }
    foreach ($relativePath in $SkillPaths) {
        $installedPath = Join-Path $Root $relativePath
        [IO.Directory]::CreateDirectory((Split-Path -Parent $installedPath)) | Out-Null
        [IO.File]::Copy($expectedSkills[$relativePath], $installedPath)
        $files += [ordered]@{ path = $relativePath; sha256 = Get-Sha $installedPath }
    }
    Set-FixtureText (Join-Path $Root '.agent-standards/state.json') (ConvertTo-Json -InputObject ([ordered]@{ version = 1; overlayRequired = $true; files = $files }) -Depth 5)
}

$legacyNine = @(
    'skills/domain-modeling/SKILL.md'
    'skills/grill-with-docs/SKILL.md'
    'skills/grill-with-docs/agents/openai.yaml'
    'skills/grilling/SKILL.md'
    'skills/review-readiness/SKILL.md'
    'skills/review-readiness/agents/openai.yaml'
    'skills/wayfinder/SKILL.md'
    'skills/wayfinder/agents/openai.yaml'
)
$upgradeCases = @(
    @{ Name = 'nine-file'; Harness = 'Codex'; Root = '.codex'; Instructions = 'AGENTS.md'; Skills = $legacyNine }
    @{ Name = 'full-codex'; Harness = 'Codex'; Root = '.codex'; Instructions = 'AGENTS.md'; Skills = $expectedSkillPaths }
    @{ Name = 'full-copilot'; Harness = 'Copilot'; Root = '.copilot'; Instructions = 'copilot-instructions.md'; Skills = @($expectedSkillPaths | Where-Object { $_ -notlike '*/agents/openai.yaml' }) }
)
foreach ($upgradeCase in $upgradeCases) {
    $upgradeHome = Join-Path $testRoot ('upgrade-' + $upgradeCase.Name)
    $legacyRoot = Join-Path $upgradeHome $upgradeCase.Root
    New-LegacyInstall $legacyRoot $upgradeCase.Instructions $upgradeCase.Skills
    Set-FixtureText (Join-Path $legacyRoot 'skills/.system/builtin/SKILL.md') 'Bundled system skill'
    Set-FixtureText (Join-Path $legacyRoot 'skills/grilling/my-notes.md') 'Unmanaged content'

    $edited = Join-Path $legacyRoot 'skills/wayfinder/SKILL.md'
    Set-FixtureText $edited 'Edited by hand'
    $harnessName = $upgradeCase.Harness.ToLowerInvariant()

    $beforePreview = Get-Snapshot $upgradeHome
    $upgradePreview = @(& $installer -Harness $upgradeCase.Harness -HomeRoot $upgradeHome -Profile work)
    Assert-True ((Get-Snapshot $upgradeHome) -ceq $beforePreview) "$($upgradeCase.Name) upgrade preview wrote files."
    Assert-True ((Get-Actions $upgradePreview $harnessName 'Remove').Count -eq ($upgradeCase.Skills.Count - 1)) "$($upgradeCase.Name) preview did not list every legacy skill file for removal."
    $backupEntry = @(Get-Actions $upgradePreview $harnessName 'BackupAndRemove')
    Assert-True ($backupEntry.Count -eq 1 -and $backupEntry[0].Path -ceq 'skills/wayfinder/SKILL.md') "$($upgradeCase.Name) preview did not plan a backup of the edited legacy file."

    & $installer -Harness $upgradeCase.Harness -HomeRoot $upgradeHome -Profile work -Apply | Out-Null
    $backups = @(Get-ChildItem -LiteralPath (Join-Path $upgradeHome '.agent-standards-backup') -Recurse -File)
    Assert-True ($backups.Count -eq 1 -and $backups[0].FullName.Replace('\', '/').EndsWith("/$harnessName/skills/wayfinder/SKILL.md") -and [IO.File]::ReadAllText($backups[0].FullName) -ceq 'Edited by hand') "$($upgradeCase.Name) upgrade did not back up the edited legacy file."
    $leftovers = @(Get-ChildItem -LiteralPath (Join-Path $legacyRoot 'skills') -Recurse -File -Force | ForEach-Object { $_.FullName.Substring($legacyRoot.Length + 1).Replace('\', '/') } | Sort-Object)
    Assert-True (($leftovers -join ',') -ceq 'skills/.system/builtin/SKILL.md,skills/grilling/my-notes.md') "$($upgradeCase.Name) upgrade left or removed the wrong legacy files: $($leftovers -join ', ')"
    Assert-True ((Get-Sha (Join-Path $upgradeHome '.agents/skills/wayfinder/SKILL.md')) -ceq (Get-Sha $expectedSkills['skills/wayfinder/SKILL.md'])) "$($upgradeCase.Name) upgrade did not install shared skills."
    $upgradedState = [IO.File]::ReadAllText((Join-Path $legacyRoot '.agent-standards/state.json')) | ConvertFrom-Json
    Assert-True ($upgradedState.version -eq 2 -and @($upgradedState.files).Count -eq 1) "$($upgradeCase.Name) state was not rewritten for instructions only."
    $again = @(& $installer -Harness $upgradeCase.Harness -HomeRoot $upgradeHome -Profile work)
    Assert-True (@($again | Where-Object { $_.PSObject.Properties['Action'] -and $_.Action -ne 'Unchanged' }).Count -eq 0) "$($upgradeCase.Name) upgrade is not idempotent."
    $checks.Add("Version 1 $($upgradeCase.Name) install moves owned skills to ~/.agents and keeps .system and unmanaged files, backing up edited copies")
}

$checks | ForEach-Object { "PASS $_" }
$resultPath = Join-Path $testRoot 'results.json'
Set-FixtureText $resultPath (ConvertTo-Json -InputObject @{ passed = $checks.Count; checks = $checks } -Depth 3)
"Passed $($checks.Count) checks. Evidence: $resultPath"
