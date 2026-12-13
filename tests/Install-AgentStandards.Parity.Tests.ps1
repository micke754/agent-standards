#Requires -Version 7.0
# Runs the PowerShell and bash installers on the same scenarios. Each scenario gives each installer its own home folder,
# then checks that both refuse the same runs and, otherwise, plan the same actions and install the same bytes.
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repositoryRoot = Split-Path -Parent $PSScriptRoot
$utf8 = New-Object System.Text.UTF8Encoding($false)
$checks = New-Object 'System.Collections.Generic.List[string]'

# Git for Windows provides bash on Windows; a bare `bash` there may be WSL.
$bash = if ($IsWindows) { Join-Path $env:ProgramFiles 'Git/bin/bash.exe' } else { (Get-Command bash -ErrorAction SilentlyContinue | Select-Object -First 1).Source }
$missing = if (-not $bash -or -not (Test-Path -LiteralPath $bash)) { 'bash' }
elseif ((& $bash -c 'command -v jq >/dev/null && echo found') -ne 'found') { 'jq' }
if ($missing) {
    if ($env:CI) { throw "Parity tests need $missing." }
    "SKIP: parity tests need $missing."
    return
}

$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('agent-standards-parity-' + [guid]::NewGuid().ToString('N'))
$fixtureRoot = Join-Path $testRoot 'checkout'
[IO.Directory]::CreateDirectory($fixtureRoot) | Out-Null
Copy-Item -LiteralPath (Join-Path $repositoryRoot 'src') -Destination $fixtureRoot -Recurse
$psInstaller = Join-Path $fixtureRoot 'src/Install-AgentStandards.ps1'
$shInstaller = Join-Path $fixtureRoot 'src/install-agent-standards.sh'
$portableRoot = Join-Path $fixtureRoot 'src/portable'

function Assert-True {
    param([bool] $Condition, [string] $Message)
    if (-not $Condition) { throw $Message }
}

function Set-FixtureText {
    param([string] $Path, [string] $Text)
    [IO.Directory]::CreateDirectory((Split-Path -Parent $Path)) | Out-Null
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}

function Get-Sha {
    param([string] $Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function New-Link {
    param([string] $Path, [string] $Target)
    $type = if ($IsWindows -and (Test-Path -LiteralPath $Target -PathType Container)) { 'Junction' } else { 'SymbolicLink' }
    New-Item -ItemType $type -Path $Path -Target $Target | Out-Null
}

# Paths, hashes and file write times, to prove a run wrote nothing. Folder times are left out because Windows
# updates a folder's time lazily after a junction is created inside it; added or removed entries still show as paths.
function Get-Snapshot {
    param([string] $Root)
    if (-not (Test-Path -LiteralPath $Root)) { return '' }
    return (@(Get-ChildItem -LiteralPath $Root -Force -Recurse | Sort-Object FullName | ForEach-Object {
        $state = if ($_.PSIsContainer) { 'dir' } else { "$(Get-Sha $_.FullName) $($_.LastWriteTimeUtc.Ticks)" }
        "$($_.FullName.Substring($Root.Length)) $state"
    }) -join "`n")
}

# Paths and hashes only, comparable across two homes. Backup folders are named by time, so the name is replaced.
function Get-Tree {
    param([string] $Root)
    if (-not (Test-Path -LiteralPath $Root)) { return '' }
    return (@(Get-ChildItem -LiteralPath $Root -Force -Recurse | ForEach-Object {
        $relative = $_.FullName.Substring($Root.Length).Replace('\', '/') -replace '/\.agent-standards-backup/[^/]+', '/.agent-standards-backup/<time>'
        $hash = if ($_.PSIsContainer) { 'dir' } else { Get-Sha $_.FullName }
        "$relative $hash"
    } | Sort-Object -CaseSensitive) -join "`n")
}

function Format-Entry {
    param([string] $Target, [string] $Path, [string] $Action, [string] $Current, [string] $Desired, [string] $Backup)
    $backupPath = if ($Backup) { $Backup.Replace('\', '/') -replace '^.*/\.agent-standards-backup/[^/]+/', '' } else { '' }
    return "$Target|$Path|$Action|$Current|$Desired|$backupPath"
}

# Runs one installer with options named after the PowerShell parameters. Returns its refusal, or its planned entries and StateChanged.
function Invoke-Installer {
    param([string] $Kind, [string] $HomeRoot, [hashtable] $Options)
    if ($Kind -eq 'ps') {
        $parameters = @{ HomeRoot = $HomeRoot }
        foreach ($name in 'Harness', 'Profile', 'AdoptionFile') { if ($Options.ContainsKey($name)) { $parameters[$name] = $Options[$name] } }
        foreach ($name in 'SharedInstructions', 'Apply') { if ($Options[$name]) { $parameters[$name] = $true } }
        try { $output = @(& $psInstaller @parameters) }
        catch { return [pscustomobject]@{ Failure = $_.Exception.Message; Entries = @(); StateChanged = $false } }
        return [pscustomobject]@{
            Failure = $null
            Entries = @($output | Where-Object { $_.PSObject.Properties['Action'] } | ForEach-Object { Format-Entry $_.Target $_.Path $_.Action $_.CurrentHash $_.DesiredHash $_.Backup })
            StateChanged = [bool]$output[-1].StateChanged
        }
    }
    $start = [Diagnostics.ProcessStartInfo]::new($bash)
    $arguments = @($shInstaller, '--home-root', $HomeRoot)
    if ($Options.ContainsKey('Harness')) { $arguments += '--harness', (@($Options.Harness) -join ',').ToLowerInvariant() }
    if ($Options.ContainsKey('Profile')) { $arguments += '--profile', $Options.Profile }
    if ($Options.ContainsKey('AdoptionFile')) { $arguments += '--adoption-file', $Options.AdoptionFile }
    if ($Options['SharedInstructions']) { $arguments += '--shared-instructions' }
    if ($Options['Apply']) { $arguments += '--apply' }
    foreach ($argument in $arguments) { $start.ArgumentList.Add($argument) }
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = $utf8
    $start.StandardErrorEncoding = $utf8
    $process = [Diagnostics.Process]::Start($start)
    $stdout = $process.StandardOutput.ReadToEndAsync()
    $stderr = $process.StandardError.ReadToEnd()
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) {
        return [pscustomobject]@{ Failure = "$($stderr.Trim()) (exit $($process.ExitCode))"; Entries = @(); StateChanged = $false }
    }
    $entries = @()
    $stateChanged = $null
    foreach ($line in @($stdout.Result -split "`n" | Select-Object -Skip 1)) {
        if ($line -match '^StateChanged: (True|False)$') { $stateChanged = $Matches[1] -eq 'True'; continue }
        $fields = $line.Split("`t")
        if ($fields.Count -ne 6) { continue }
        $fields = @($fields | ForEach-Object { if ($_ -eq '-') { '' } else { $_ } })
        $entries += Format-Entry @fields
    }
    Assert-True ($null -ne $stateChanged) "bash printed no StateChanged line: $($stdout.Result)"
    return [pscustomobject]@{ Failure = $null; Entries = $entries; StateChanged = $stateChanged }
}

function New-Homes {
    param([string] $Name)
    return @{ ps = Join-Path $testRoot "$Name-ps"; sh = Join-Path $testRoot "$Name-sh" }
}

# Runs both installers, each in its own home, and compares the outcomes. With -Refusal, both must refuse with that text and write nothing.
function Invoke-Both {
    param([string] $Name, [hashtable] $Homes, [hashtable] $Options, [string] $Refusal)
    $before = @{ ps = Get-Snapshot $Homes.ps; sh = Get-Snapshot $Homes.sh }
    $results = @{ ps = Invoke-Installer 'ps' $Homes.ps $Options; sh = Invoke-Installer 'sh' $Homes.sh $Options }
    foreach ($kind in 'ps', 'sh') {
        $failure = $results[$kind].Failure
        if ($Refusal) {
            Assert-True ($failure -and $failure -like "*$Refusal*") "${Name}: $kind expected refusal '$Refusal'; received '$failure'."
            $after = Get-Snapshot $Homes[$kind]
            $difference = Compare-Object ($before[$kind] -split "`n") ($after -split "`n") | Select-Object -First 6 | Out-String
            Assert-True ($after -ceq $before[$kind]) "${Name}: $kind refusal modified its home.`n$difference"
        }
        else { Assert-True (-not $failure) "${Name}: $kind failed: $failure" }
    }
    if (-not $Refusal) {
        $difference = Compare-Object $results.ps.Entries $results.sh.Entries -SyncWindow 0 | Select-Object -First 6 | Out-String
        Assert-True (($results.ps.Entries -join "`n") -ceq ($results.sh.Entries -join "`n")) "${Name}: planned entries differ.`n$difference"
        Assert-True ($results.ps.StateChanged -eq $results.sh.StateChanged) "${Name}: StateChanged differs."
        $psTree = Get-Tree $Homes.ps
        $shTree = Get-Tree $Homes.sh
        $difference = Compare-Object ($psTree -split "`n") ($shTree -split "`n") | Select-Object -First 6 | Out-String
        Assert-True ($psTree -ceq $shTree) "${Name}: installed files differ.`n$difference"
    }
    $checks.Add($(if ($Refusal) { "$Name refused by both: $Refusal" } else { "$Name matches" }))
    return $results
}

# One installer runs over a home and must find nothing to do, writing no bytes and touching no timestamps.
function Assert-NoChange {
    param([string] $Name, [string] $Kind, [string] $HomeRoot, [hashtable] $Options)
    $before = Get-Snapshot $HomeRoot
    $result = Invoke-Installer $Kind $HomeRoot $Options
    Assert-True (-not $result.Failure) "${Name}: $Kind failed: $($result.Failure)"
    Assert-True (@($result.Entries | Where-Object { $_.Split('|')[2] -ne 'Unchanged' }).Count -eq 0) "${Name}: $Kind planned changes."
    Assert-True (-not $result.StateChanged) "${Name}: $Kind rewrote state."
    Assert-True ((Get-Snapshot $HomeRoot) -ceq $before) "${Name}: $Kind changed bytes or timestamps."
    $checks.Add("$Name leaves the home unchanged")
}

function Get-Actions {
    param($Result, [string] $Target, [string] $Action)
    return @($Result.Entries | Where-Object { $parts = $_.Split('|'); $parts[0] -eq $Target -and $parts[2] -eq $Action })
}

$all = @{ Harness = 'All'; Profile = 'work' }
$allApply = @{ Harness = 'All'; Profile = 'work'; Apply = $true }

# --- Fresh homes -------------------------------------------------------------
$main = New-Homes 'main'
$preview = Invoke-Both 'Clean dry run of every harness' $main $all
Assert-True (-not (Test-Path -LiteralPath $main.sh)) 'bash dry run created the home folder.'
Assert-True ((Get-Actions $preview.sh 'claude' 'Create').Count -gt 1) 'bash dry run planned no Claude files.'
Invoke-Both 'Clean apply of every harness' $main $allApply | Out-Null
Invoke-Both 'Default run without a profile' (New-Homes 'default') @{ Apply = $true } | Out-Null
Invoke-Both 'Shared instructions on a fresh home' (New-Homes 'shared') @{ Harness = 'Claude', 'Pi'; SharedInstructions = $true; Apply = $true } | Out-Null

$blank = New-Homes 'blank'
$policySkill = Join-Path $portableRoot 'skills/productivity/handoff/SKILL.md'
$policyOriginal = [IO.File]::ReadAllText($policySkill)
Set-FixtureText $policySkill ($policyOriginal -replace '(?m)^disable-model-invocation:\s*true\s*\r?\n', '')
Invoke-Both 'Invocation policy mismatch' $blank $allApply 'invocation policy differs' | Out-Null
Set-FixtureText $policySkill $policyOriginal
Set-FixtureText (Join-Path $portableRoot 'skills/productivity/added-skill/SKILL.md') "---`nname: added-skill`ndescription: Added.`n---`n"
$strayCases = [ordered]@{
    'skills/domain-modeling/SKILL.md' = 'outside a skills/<category>/<skill>/ folder'
    'skills/stray.md' = 'outside a skills/<category>/<skill>/ folder'
    'skills/engineering/added-skill/SKILL.md' = 'skill names must be unique'
    'skills/engineering/no-skill-file/README.md' = 'has no SKILL.md'
}
foreach ($strayPath in $strayCases.Keys) {
    $strayFull = Join-Path $portableRoot $strayPath
    Set-FixtureText $strayFull 'Stray'
    Invoke-Both "Catalog file $strayPath" $blank $allApply $strayCases[$strayPath] | Out-Null
    Remove-Item -LiteralPath $strayFull
    $strayFolder = Split-Path -Parent $strayFull
    if (@(Get-ChildItem -LiteralPath $strayFolder -Force).Count -eq 0) { Remove-Item -LiteralPath $strayFolder }
}
Remove-Item -LiteralPath (Join-Path $portableRoot 'skills/productivity/added-skill') -Recurse

Invoke-Both 'Unknown profile' $blank @{ Profile = 'absent'; Apply = $true } "Unknown profile 'absent'. Available: work." | Out-Null
Invoke-Both 'Profile outside the profiles folder' $blank @{ Profile = '../portable/AGENTS'; Apply = $true } 'Unknown profile' | Out-Null
Set-FixtureText (Join-Path $fixtureRoot 'src/profiles/empty.md') "  `n"
Invoke-Both 'Empty profile' $blank @{ Profile = 'empty'; Apply = $true } 'must not be empty' | Out-Null
Remove-Item -LiteralPath (Join-Path $fixtureRoot 'src/profiles/empty.md')

Invoke-Both 'Home inside the source checkout' @{ ps = $portableRoot; sh = $portableRoot } $allApply 'must not overlap' | Out-Null
$blocked = New-Homes 'blocked'
foreach ($h in $blocked.Values) { Set-FixtureText (Join-Path $h '.agents/skills') 'Blocks a destination folder' }
Invoke-Both 'File where a folder belongs' $blocked $allApply 'Parent is not a directory' | Out-Null
$blockedState = New-Homes 'blocked-state'
foreach ($h in $blockedState.Values) { Set-FixtureText (Join-Path $h '.codex/.agent-standards') 'Blocks installer state' }
Invoke-Both 'File where the state folder belongs' $blockedState @{ Apply = $true } 'Parent is not a directory' | Out-Null

$linked = New-Homes 'link'
$rootLinked = New-Homes 'root-link'
foreach ($kind in 'ps', 'sh') {
    $destination = Join-Path $testRoot "link-destination-$kind"
    [IO.Directory]::CreateDirectory($destination) | Out-Null
    [IO.Directory]::CreateDirectory((Join-Path $linked[$kind] '.agents')) | Out-Null
    New-Link (Join-Path $linked[$kind] '.agents/skills') $destination
    [IO.Directory]::CreateDirectory($rootLinked[$kind]) | Out-Null
    New-Link (Join-Path $rootLinked[$kind] '.claude') $destination
}
Invoke-Both 'Link inside a target' $linked $allApply 'Refusing reparse point' | Out-Null
Invoke-Both 'Target folder that is a link' $rootLinked @{ Harness = 'Claude'; Apply = $true } 'Refusing reparse point' | Out-Null
foreach ($kind in 'ps', 'sh') {
    Assert-True (@(Get-ChildItem -LiteralPath (Join-Path $testRoot "link-destination-$kind") -Force).Count -eq 0) "$kind wrote through a link."
}
$linkedHome = New-Homes 'linked-home'
foreach ($kind in 'ps', 'sh') {
    $realHome = Join-Path $testRoot "real-home-$kind"
    [IO.Directory]::CreateDirectory($realHome) | Out-Null
    New-Link $linkedHome[$kind] $realHome
}
Invoke-Both 'Home folder reached through a link' $linkedHome @{ Harness = 'Claude'; Profile = 'work'; Apply = $true } | Out-Null

$omarchy = New-Homes 'omarchy'
foreach ($h in $omarchy.Values) {
    Set-FixtureText (Join-Path $h '.agents/AGENTS.md') "<!-- Your instructions for every coding agent. -->`n"
    [IO.Directory]::CreateDirectory((Join-Path $h '.copilot')) | Out-Null
    New-Link (Join-Path $h '.copilot/copilot-instructions.md') (Join-Path $h '.agents/AGENTS.md')
}
Invoke-Both 'Harness instructions file that is a link' $omarchy $allApply 'is a link, probably to a shared instructions file' | Out-Null
Invoke-Both 'Unowned shared instructions file' $omarchy @{ Harness = 'All'; Profile = 'work'; SharedInstructions = $true; Apply = $true } 'Unowned installed file' | Out-Null

# --- Homes with installer state, which the bash installer reads with jq -----------------
Assert-NoChange 'PowerShell rerun of a PowerShell install' 'ps' $main.ps $allApply
Assert-NoChange 'bash rerun of a bash install' 'sh' $main.sh $allApply
Assert-NoChange 'bash run over a PowerShell install' 'sh' $main.ps $allApply
Assert-NoChange 'PowerShell run over a bash install' 'ps' $main.sh $allApply

$domainSource = Join-Path $portableRoot 'skills/engineering/domain-modeling/SKILL.md'
$domainOriginal = [IO.File]::ReadAllText($domainSource)
$addedSkill = Join-Path $portableRoot 'skills/productivity/added-skill/SKILL.md'
$addedSkillText = "---`nname: added-skill`ndescription: Added to the catalog.`n---`n"
Set-FixtureText $domainSource ($domainOriginal + "`nSource evolution.`n")
Set-FixtureText (Join-Path $portableRoot 'skills/engineering/domain-modeling/notes.md') 'New resource'
Set-FixtureText $addedSkill $addedSkillText
Invoke-Both 'Changed, added and new skill files' $main $allApply | Out-Null
Remove-Item -LiteralPath (Join-Path $portableRoot 'skills/engineering/domain-modeling/notes.md')
Remove-Item -LiteralPath (Split-Path -Parent $addedSkill) -Recurse
$retire = Invoke-Both 'Preview of retired skill files' $main $all
Assert-True ((Get-Actions $retire.sh 'claude' 'Remove').Count -eq 2) 'Retired files were not planned for removal.'
foreach ($h in $main.Values) { Set-FixtureText (Join-Path $h '.claude/skills/added-skill/SKILL.md') 'Edited by hand' }
Invoke-Both 'Edited retired file' $main $allApply 'Installed drift at retired' | Out-Null
foreach ($h in $main.Values) {
    Set-FixtureText (Join-Path $h '.claude/skills/added-skill/SKILL.md') $addedSkillText
    Set-FixtureText (Join-Path $h '.agents/skills/added-skill/keep.txt') 'Unmanaged content'
}
Invoke-Both 'Removal of retired skill files' $main $allApply | Out-Null

foreach ($driftPath in '.agents/skills/wayfinder/agents/openai.yaml', '.pi/agent/AGENTS.md') {
    $originals = @{}
    foreach ($kind in 'ps', 'sh') {
        $full = Join-Path $main[$kind] $driftPath
        $originals[$kind] = [IO.File]::ReadAllBytes($full)
        Set-FixtureText $full 'Independent edit'
    }
    Invoke-Both "Edited $driftPath" $main $allApply 'Installed drift' | Out-Null
    foreach ($h in $main.Values) { Remove-Item -LiteralPath (Join-Path $h $driftPath) }
    Invoke-Both "Deleted $driftPath" $main $allApply 'Installed drift' | Out-Null
    foreach ($kind in 'ps', 'sh') { [IO.File]::WriteAllBytes((Join-Path $main[$kind] $driftPath), $originals[$kind]) }
}
Invoke-Both 'Preview after dropping the profile' $main @{ Harness = 'All' } | Out-Null

foreach ($kind in 'ps', 'sh') {
    $statePath = Join-Path $main[$kind] '.codex/.agent-standards/state.json'
    $stateOriginal = [IO.File]::ReadAllText($statePath)
    $wrongTarget = $stateOriginal | ConvertFrom-Json
    $wrongTarget.target = 'copilot'
    Set-FixtureText $statePath (ConvertTo-Json -InputObject $wrongTarget -Depth 5)
}
Invoke-Both 'State for another target' $main $allApply 'belongs to another target' | Out-Null
foreach ($h in $main.Values) { Set-FixtureText (Join-Path $h '.codex/.agent-standards/state.json') '{"version":1,"overlayRequired":true,"files":[]}' }
Invoke-Both 'Incomplete version 1 state' $main $allApply 'Unsupported or incomplete installer state' | Out-Null
foreach ($h in $main.Values) {
    $unsafe = [ordered]@{ version = 2; target = 'codex'; profile = 'work'; files = @([ordered]@{ path = 'skills/../config.toml'; sha256 = ('0' * 64) }) }
    Set-FixtureText (Join-Path $h '.codex/.agent-standards/state.json') (ConvertTo-Json -InputObject $unsafe -Depth 5)
}
Invoke-Both 'State naming an unsafe path' $main $allApply 'Invalid inventory' | Out-Null

$switch = New-Homes 'switch'
$shared = @{ Harness = 'All'; Profile = 'work'; SharedInstructions = $true }
Invoke-Both 'Install before switching to shared instructions' $switch $allApply | Out-Null
Invoke-Both 'Preview of the switch to shared instructions' $switch $shared | Out-Null
$piOriginal = @{}
foreach ($kind in 'ps', 'sh') {
    $piInstructions = Join-Path $switch[$kind] '.pi/agent/AGENTS.md'
    $piOriginal[$kind] = [IO.File]::ReadAllBytes($piInstructions)
    Set-FixtureText $piInstructions 'Edited by hand'
}
Invoke-Both 'Switch with an edited harness instructions file' $switch ($shared + @{ Apply = $true }) 'Installed drift at retired' | Out-Null
foreach ($kind in 'ps', 'sh') { [IO.File]::WriteAllBytes((Join-Path $switch[$kind] '.pi/agent/AGENTS.md'), $piOriginal[$kind]) }
Invoke-Both 'Switch to shared instructions' $switch ($shared + @{ Apply = $true }) | Out-Null

$adoption = New-Homes 'adoption'
foreach ($h in $adoption.Values) { Set-FixtureText (Join-Path $h '.claude/CLAUDE.md') "# My existing Claude instructions`n" }
$adoptionPath = Join-Path $testRoot 'private/adoption.json'
$claudeOptions = @{ Harness = 'Claude'; Profile = 'work'; AdoptionFile = $adoptionPath }
Set-FixtureText $adoptionPath (ConvertTo-Json -InputObject @{ files = @(@{ target = 'claude'; path = 'CLAUDE.md'; sha256 = ('0' * 64) }) } -Depth 4)
Invoke-Both 'Adoption with a stale hash' $adoption ($claudeOptions + @{ Apply = $true }) 'Unowned installed file' | Out-Null
Set-FixtureText $adoptionPath (ConvertTo-Json -InputObject @{ files = @(@{ target = 'claude'; path = 'CLAUDE.md'; sha256 = Get-Sha (Join-Path $adoption.ps '.claude/CLAUDE.md') }) } -Depth 4)
$adopt = Invoke-Both 'Adoption preview' $adoption $claudeOptions
Assert-True ((Get-Actions $adopt.sh 'claude' 'AdoptAndUpdate').Count -eq 1) 'Adoption preview did not disclose the replacement.'
Invoke-Both 'Adoption' $adoption ($claudeOptions + @{ Apply = $true }) | Out-Null
Invoke-Both 'Adoption over a baseline' $adoption ($claudeOptions + @{ Apply = $true }) 'only for initial adoption' | Out-Null

$invalidAdoption = Join-Path $testRoot 'private/invalid-adoption.json'
foreach ($invalidEntry in @(
    @{ target = 'codex'; path = 'config.toml'; sha256 = ('0' * 64) }
    @{ path = 'AGENTS.md'; sha256 = ('0' * 64) }
    @{ target = 'claude'; path = 'CLAUDE.md'; sha256 = ('0' * 64) }
)) {
    Set-FixtureText $invalidAdoption (ConvertTo-Json -InputObject @{ files = @($invalidEntry) } -Depth 4)
    Invoke-Both "Adoption entry $($invalidEntry.path)" $blank @{ Profile = 'work'; AdoptionFile = $invalidAdoption; Apply = $true } 'Invalid inventory' | Out-Null
}
Set-FixtureText $invalidAdoption (ConvertTo-Json -InputObject @{ files = @(@{ target = 'codex'; path = 'AGENTS.md'; sha256 = ('0' * 64) }) } -Depth 4)
Invoke-Both 'Adoption of an absent file' $blank @{ Profile = 'work'; AdoptionFile = $invalidAdoption; Apply = $true } 'Adoption expected an existing file' | Out-Null

$sharedAdoption = Join-Path $testRoot 'private/shared-adoption.json'
Set-FixtureText $sharedAdoption (ConvertTo-Json -InputObject @{ files = @(@{ target = 'agents'; path = 'AGENTS.md'; sha256 = Get-Sha (Join-Path $omarchy.ps '.agents/AGENTS.md') }) } -Depth 4)
Invoke-Both 'Shared instructions with adoption' $omarchy ($shared + @{ AdoptionFile = $sharedAdoption; Apply = $true }) | Out-Null
Invoke-Both 'Shared instructions rerun' $omarchy $shared | Out-Null

# Version 1 kept skills under ~/.codex. The upgrade moves owned copies to ~/.agents and backs up an edited one.
$upgrade = New-Homes 'upgrade'
foreach ($h in $upgrade.Values) {
    $legacyRoot = Join-Path $h '.codex'
    Set-FixtureText (Join-Path $legacyRoot 'AGENTS.md') "# Old instructions`n"
    $files = @([ordered]@{ path = 'AGENTS.md'; sha256 = Get-Sha (Join-Path $legacyRoot 'AGENTS.md') })
    foreach ($sourceFile in Get-ChildItem -LiteralPath (Join-Path $portableRoot 'skills') -File -Recurse) {
        $relativePath = $sourceFile.FullName.Substring($portableRoot.Length + 1).Replace('\', '/') -creplace '^skills/(engineering|productivity)/', 'skills/'
        $installedPath = Join-Path $legacyRoot $relativePath
        [IO.Directory]::CreateDirectory((Split-Path -Parent $installedPath)) | Out-Null
        [IO.File]::Copy($sourceFile.FullName, $installedPath)
        $files += [ordered]@{ path = $relativePath; sha256 = Get-Sha $installedPath }
    }
    Set-FixtureText (Join-Path $legacyRoot '.agent-standards/state.json') (ConvertTo-Json -InputObject ([ordered]@{ version = 1; overlayRequired = $true; files = $files }) -Depth 5)
    Set-FixtureText (Join-Path $legacyRoot 'skills/.system/builtin/SKILL.md') 'Bundled system skill'
    Set-FixtureText (Join-Path $legacyRoot 'skills/wayfinder/SKILL.md') 'Edited by hand'
}
$upgradePreview = Invoke-Both 'Version 1 upgrade preview' $upgrade @{ Profile = 'work' }
Assert-True ((Get-Actions $upgradePreview.sh 'codex' 'BackupAndRemove').Count -eq 1) 'Upgrade preview did not plan a backup.'
Invoke-Both 'Version 1 upgrade' $upgrade @{ Profile = 'work'; Apply = $true } | Out-Null

$checks | ForEach-Object { "PASS $_" }
"Passed $($checks.Count) parity checks. Fixture: $testRoot"
