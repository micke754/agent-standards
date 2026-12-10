[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repositoryRoot = Split-Path -Parent $PSScriptRoot
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('agent-standards-tests-' + [guid]::NewGuid().ToString('N'))
$fixtureRoot = Join-Path $testRoot 'checkout'
$targetRoot = Join-Path $testRoot 'restored/.codex'
$overlayPath = Join-Path $testRoot 'private/AGENTS.overlay.md'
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
    $entries = @(Get-ChildItem -LiteralPath $Root -File -Force -Recurse | Sort-Object FullName | ForEach-Object {
        [ordered]@{
            path = $_.FullName.Substring($Root.Length)
            hash = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
            written = $_.LastWriteTimeUtc.Ticks
        }
    })
    return ConvertTo-Json -InputObject $entries -Depth 4 -Compress
}

function Assert-Refused {
    param([scriptblock] $Operation, [string] $Expected, [string] $Root = $targetRoot)
    $before = Get-Snapshot $Root
    $failure = $null
    try { & $Operation | Out-Null } catch { $failure = $_.Exception.Message }
    Assert-True ($null -ne $failure -and $failure -like "*$Expected*") "Expected refusal '$Expected'; received '$failure'."
    Assert-True ((Get-Snapshot $Root) -ceq $before) 'A refused operation modified the target.'
    $checks.Add("Refused without writes: $Expected")
}

[IO.Directory]::CreateDirectory($fixtureRoot) | Out-Null
Copy-Item -LiteralPath (Join-Path $repositoryRoot 'src') -Destination $fixtureRoot -Recurse
$installer = Join-Path $fixtureRoot 'src/Install-AgentStandards.ps1'
$portableRoot = Join-Path $fixtureRoot 'src/portable'
$expectedSources = @{}
foreach ($sourceFile in Get-ChildItem -LiteralPath $portableRoot -File -Recurse) {
    $sourceRelativePath = $sourceFile.FullName.Substring($portableRoot.Length + 1).Replace('\', '/')
    $installedRelativePath = $sourceRelativePath -creplace '^skills/(engineering|productivity)/', 'skills/'
    Assert-True (-not $expectedSources.ContainsKey($installedRelativePath)) "Duplicate installed path '$installedRelativePath'."
    $expectedSources[$installedRelativePath] = $sourceFile.FullName
}
$expectedPaths = @($expectedSources.Keys | Sort-Object)
$overlayText = "# Restored local rules`n`nDo not run Python or the Databricks CLI locally.`n"
Set-FixtureText $overlayPath $overlayText

Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixtureRoot '.local'))) 'Restored checkout unexpectedly contains local state.'
$preview = @(& $installer -TargetRoot $targetRoot -OverlayPath $overlayPath)
Assert-True (-not (Test-Path -LiteralPath $targetRoot)) 'Dry run created the target.'
Assert-True ($preview[-1].Mode -eq 'DryRun' -and @($preview | Where-Object { $_.PSObject.Properties['Action'] -and $_.Action -eq 'Create' }).Count -eq $expectedPaths.Count) 'Unexpected clean restore plan.'
$checks.Add('Clean restore dry run creates no files or directories')

& $installer -TargetRoot $targetRoot -OverlayPath $overlayPath -Apply | Out-Null
$sharedText = [IO.File]::ReadAllText((Join-Path $portableRoot 'AGENTS.md')).Trim()
$codexText = [IO.File]::ReadAllText((Join-Path $fixtureRoot 'src/harness/codex.md')).Trim()
$expectedCodexPortable = $sharedText + "`n`n" + $codexText + "`n"
$expectedGlobal = $sharedText + "`n`n" + $codexText + "`n`n" + $overlayText.Trim() + "`n"
$expectedCopilot = $sharedText + "`n`n" + $overlayText.Trim() + "`n"
Assert-True ($sharedText -cnotmatch '(?m)^## Work routing') 'Shared standards still contain the Codex work-routing section.'
Assert-True ([IO.File]::ReadAllText((Join-Path $targetRoot 'AGENTS.md')) -ceq $expectedGlobal) 'Clean restore lost the separate overlay.'
Assert-True (@(Get-ChildItem -LiteralPath $targetRoot -Recurse -File -Force).Count -eq ($expectedPaths.Count + 1)) 'Clean restore wrote unlisted files.'
foreach ($relativePath in $expectedPaths) {
    if ($relativePath -eq 'AGENTS.md') { continue }
    $sourceHash = (Get-FileHash -LiteralPath $expectedSources[$relativePath] -Algorithm SHA256).Hash
    $installedHash = (Get-FileHash -LiteralPath (Join-Path $targetRoot $relativePath) -Algorithm SHA256).Hash
    Assert-True ($installedHash -ceq $sourceHash) "Clean restore changed '$relativePath'."
}
$checks.Add('Clean restore installs every source resource byte-for-byte plus state, preserving the separate overlay')

$installedState = [IO.File]::ReadAllText((Join-Path $targetRoot '.agent-standards/state.json')) | ConvertFrom-Json
$statePaths = @($installedState.files.path | Sort-Object)
Assert-True (($statePaths -join ',') -ceq ($expectedPaths -join ',')) 'Grouped sources changed flat baseline keys.'
foreach ($entry in $installedState.files) {
    $expectedHash = (Get-FileHash -LiteralPath (Join-Path $targetRoot $entry.path) -Algorithm SHA256).Hash.ToLowerInvariant()
    Assert-True ($entry.sha256 -ceq $expectedHash) "Baseline hash differs at '$($entry.path)'."
}
Assert-True (-not (Test-Path -LiteralPath (Join-Path $targetRoot 'skills/engineering'))) 'Engineering category leaked into the installation.'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $targetRoot 'skills/productivity'))) 'Productivity category leaked into the installation.'
$checks.Add('Grouped sources retain flat installed paths, baseline keys and byte hashes')

$beforeRepeat = Get-Snapshot $targetRoot
$repeat = @(& $installer -TargetRoot $targetRoot -OverlayPath $overlayPath -Apply)
Assert-True (-not $repeat[-1].StateChanged) 'Idempotent apply rewrote state.'
Assert-True ((Get-Snapshot $targetRoot) -ceq $beforeRepeat) 'Idempotent apply changed bytes or timestamps.'
$checks.Add('Repeated apply preserves all bytes and timestamps')

$copilotTarget = Join-Path $testRoot 'restored/.copilot'
& $installer -Harness Copilot -TargetRoot $copilotTarget -OverlayPath $overlayPath -Apply | Out-Null
$copilotPaths = @($expectedPaths | Where-Object { $_ -notlike '*/agents/openai.yaml' -and $_ -ne 'AGENTS.md' })
Assert-True ([IO.File]::ReadAllText((Join-Path $copilotTarget 'copilot-instructions.md')) -ceq $expectedCopilot) 'Copilot instructions lost the global standards or overlay.'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $copilotTarget 'AGENTS.md'))) 'Copilot install wrote Codex instructions.'
Assert-True (@(Get-ChildItem -LiteralPath $copilotTarget -Recurse -File -Force -Filter 'openai.yaml').Count -eq 0) 'Copilot install wrote Codex UI metadata.'
Assert-True (@(Get-ChildItem -LiteralPath $copilotTarget -Recurse -File -Force).Count -eq ($copilotPaths.Count + 2)) 'Copilot install wrote unlisted files.'
foreach ($relativePath in $copilotPaths) {
    $sourceHash = (Get-FileHash -LiteralPath $expectedSources[$relativePath] -Algorithm SHA256).Hash
    $installedHash = (Get-FileHash -LiteralPath (Join-Path $copilotTarget $relativePath) -Algorithm SHA256).Hash
    Assert-True ($installedHash -ceq $sourceHash) "Copilot install changed '$relativePath'."
}
$checks.Add('Copilot harness installs instructions as copilot-instructions.md and skills without Codex metadata')

foreach ($relativePath in @($expectedPaths | Where-Object { $_ -like '*/agents/openai.yaml' })) {
    $skillRoot = Split-Path -Parent (Split-Path -Parent $expectedSources[$relativePath])
    $manualOnly = [IO.File]::ReadAllText($expectedSources[$relativePath]) -match 'allow_implicit_invocation:\s*false'
    $frontmatter = ([IO.File]::ReadAllText((Join-Path $skillRoot 'SKILL.md')) -split '(?m)^---\s*$')[1]
    Assert-True ($manualOnly -eq ($frontmatter -match '(?m)^disable-model-invocation:\s*true\s*$')) "Invocation policy differs between harnesses at '$relativePath'."
}
$checks.Add('Codex implicit-invocation policy matches Copilot disable-model-invocation for every skill')

Assert-Refused { & $installer -Harness Copilot -TargetRoot $targetRoot -OverlayPath $overlayPath -Apply } 'Invalid inventory'
Assert-Refused { & $installer -TargetRoot $copilotTarget -OverlayPath $overlayPath -Apply } 'Invalid inventory' $copilotTarget
$checks.Add('Each harness refuses a target owned by the other harness')

$domainSource = Join-Path $portableRoot 'skills/engineering/domain-modeling/SKILL.md'
$domainInstalled = Join-Path $targetRoot 'skills/domain-modeling/SKILL.md'
$domainOriginal = [IO.File]::ReadAllText($domainSource)
Set-FixtureText $domainSource ($domainOriginal + "`nSource evolution.`n")
$addedResource = Join-Path $portableRoot 'skills/engineering/domain-modeling/notes.md'
$addedSkill = Join-Path $portableRoot 'skills/productivity/added-skill/SKILL.md'
Set-FixtureText $addedResource 'New resource'
Set-FixtureText $addedSkill "---`nname: added-skill`ndescription: Added to the catalog.`n---`n"
$unmanagedPaths = @('config.toml', 'sessions/keep.json', 'skills/domain-modeling/personal.txt', '.agent-standards/keep.txt')
foreach ($unmanagedPath in $unmanagedPaths) { Set-FixtureText (Join-Path $targetRoot $unmanagedPath) 'Unmanaged content' }
$unmanagedBefore = $unmanagedPaths | ForEach-Object { (Get-FileHash -LiteralPath (Join-Path $targetRoot $_) -Algorithm SHA256).Hash }
& $installer -TargetRoot $targetRoot -OverlayPath $overlayPath -Apply | Out-Null
Assert-True ([IO.File]::ReadAllText($domainInstalled) -ceq [IO.File]::ReadAllText($domainSource)) 'Source failed to converge.'
Assert-True ([IO.File]::ReadAllText((Join-Path $targetRoot 'skills/domain-modeling/notes.md')) -ceq 'New resource') 'A new resource in a skill folder was not discovered.'
Assert-True (Test-Path -LiteralPath (Join-Path $targetRoot 'skills/added-skill/SKILL.md') -PathType Leaf) 'A new skill folder was not discovered.'
$unmanagedAfter = $unmanagedPaths | ForEach-Object { (Get-FileHash -LiteralPath (Join-Path $targetRoot $_) -Algorithm SHA256).Hash }
Assert-True (($unmanagedBefore -join ',') -ceq ($unmanagedAfter -join ',')) 'Unmanaged runtime files changed.'
$checks.Add('New skills and skill resources are discovered; unmanaged runtime files stay untouched')

$strayCases = [ordered]@{
    'skills/domain-modeling/SKILL.md' = 'outside a skills/<category>/<skill>/ folder'
    'skills/stray.md' = 'outside a skills/<category>/<skill>/ folder'
    'skills/engineering/added-skill/SKILL.md' = 'skill names must be unique'
    'skills/engineering/no-skill-file/README.md' = 'has no SKILL.md'
}
foreach ($strayPath in $strayCases.Keys) {
    $strayFull = Join-Path $portableRoot $strayPath
    Set-FixtureText $strayFull 'Stray'
    Assert-Refused { & $installer -TargetRoot $targetRoot -OverlayPath $overlayPath -Apply } $strayCases[$strayPath]
    [IO.File]::Delete($strayFull)
    $strayFolder = Split-Path -Parent $strayFull
    if (@(Get-ChildItem -LiteralPath $strayFolder -Force).Count -eq 0) { [IO.Directory]::Delete($strayFolder) }
}

[IO.File]::Delete($addedResource)
[IO.File]::Delete($addedSkill)
[IO.Directory]::Delete((Split-Path -Parent $addedSkill))
$retirePreview = @(& $installer -TargetRoot $targetRoot -OverlayPath $overlayPath)
Assert-True (@($retirePreview | Where-Object { $_.PSObject.Properties['Action'] -and $_.Action -eq 'Remove' }).Count -eq 2) 'Preview did not list retired files for removal.'
Assert-True (Test-Path -LiteralPath (Join-Path $targetRoot 'skills/added-skill/SKILL.md')) 'Preview removed a file.'
Set-FixtureText (Join-Path $targetRoot 'skills/added-skill/SKILL.md') 'Edited by hand'
Assert-Refused { & $installer -TargetRoot $targetRoot -OverlayPath $overlayPath -Apply } 'Installed drift at retired'
Set-FixtureText (Join-Path $targetRoot 'skills/added-skill/SKILL.md') "---`nname: added-skill`ndescription: Added to the catalog.`n---`n"
Set-FixtureText (Join-Path $targetRoot 'skills/added-skill/keep.txt') 'Unmanaged content'
& $installer -TargetRoot $targetRoot -OverlayPath $overlayPath -Apply | Out-Null
Assert-True (-not (Test-Path -LiteralPath (Join-Path $targetRoot 'skills/domain-modeling/notes.md'))) 'Retired resource was not removed.'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $targetRoot 'skills/added-skill/SKILL.md'))) 'Retired skill was not removed.'
Assert-True (Test-Path -LiteralPath (Join-Path $targetRoot 'skills/added-skill/keep.txt')) 'Removal deleted an unmanaged file.'
Assert-True (Test-Path -LiteralPath (Join-Path $targetRoot 'skills/domain-modeling/personal.txt')) 'Removal deleted an unmanaged file.'
$stateFiles = @(([IO.File]::ReadAllText((Join-Path $targetRoot '.agent-standards/state.json')) | ConvertFrom-Json).files.path)
Assert-True ('skills/added-skill/SKILL.md' -cnotin $stateFiles) 'State still owns a removed file.'
[IO.File]::Delete((Join-Path $targetRoot 'skills/added-skill/keep.txt'))
[IO.Directory]::Delete((Join-Path $targetRoot 'skills/added-skill'))
$checks.Add('Owned files removed from the catalog are deleted, drifted ones refuse, unmanaged files stay')

$latePath = Join-Path $targetRoot 'skills/wayfinder/agents/openai.yaml'
$lateOriginal = [IO.File]::ReadAllText($latePath)
Set-FixtureText $domainSource ($domainOriginal + "`nAnother source evolution.`n")
Set-FixtureText $latePath ($lateOriginal + "`nIndependent installed change.`n")
Assert-Refused { & $installer -TargetRoot $targetRoot -OverlayPath $overlayPath -Apply } 'Installed drift'
Set-FixtureText $latePath $lateOriginal

Set-FixtureText $domainInstalled ([IO.File]::ReadAllText($domainSource))
Assert-Refused { & $installer -TargetRoot $targetRoot -OverlayPath $overlayPath -Apply } 'Installed drift'
Set-FixtureText $domainInstalled ($domainOriginal + "`nSource evolution.`n")
$checks.Add('Installed edits are refused even when they match proposed source')

$missingPath = Join-Path $targetRoot 'skills/grilling/SKILL.md'
$missingBytes = [IO.File]::ReadAllBytes($missingPath)
[IO.File]::Delete($missingPath)
Assert-Refused { & $installer -TargetRoot $targetRoot -OverlayPath $overlayPath -Apply } 'Installed drift'
[IO.File]::WriteAllBytes($missingPath, $missingBytes)

$downgradePreview = @(& $installer -TargetRoot $targetRoot -PortableOnly)
Assert-True (@($downgradePreview | Where-Object { $_.PSObject.Properties['Action'] -and $_.Path -eq 'AGENTS.md' -and $_.Action -eq 'Update' }).Count -eq 1) 'Dropping the overlay was not disclosed as an update.'
$checks.Add('Dropping a previously installed overlay is allowed and disclosed in preview')
Assert-Refused { & $installer -TargetRoot $targetRoot -OverlayPath (Join-Path $testRoot 'absent.md') -Apply } 'Local overlay missing'
Assert-Refused { & $installer -TargetRoot $targetRoot -OverlayPath $overlayPath -AdoptionFile (Join-Path $testRoot 'absent.json') -Apply } 'only for initial adoption'

$adoptTarget = Join-Path $testRoot 'adoption/.codex'
$adoptPath = Join-Path $adoptTarget 'skills/grilling/SKILL.md'
$grillingSource = Join-Path $portableRoot 'skills/productivity/grilling/SKILL.md'
Set-FixtureText $adoptPath ([IO.File]::ReadAllText($grillingSource))
Assert-Refused { & $installer -TargetRoot $adoptTarget -OverlayPath $overlayPath -Apply } 'Unowned installed file' $adoptTarget
$adoptionPath = Join-Path $testRoot 'private/adoption.json'
$adoptionEntry = @{ path = 'skills/grilling/SKILL.md'; sha256 = ('0' * 64) }
Set-FixtureText $adoptionPath (ConvertTo-Json -InputObject @{ files = @($adoptionEntry) } -Depth 4)
Assert-Refused { & $installer -TargetRoot $adoptTarget -OverlayPath $overlayPath -AdoptionFile $adoptionPath -Apply } 'Unowned installed file' $adoptTarget
$adoptionEntry.sha256 = (Get-FileHash -LiteralPath $adoptPath -Algorithm SHA256).Hash
Set-FixtureText $adoptionPath (ConvertTo-Json -InputObject @{ files = @($adoptionEntry) } -Depth 4)
Set-FixtureText $grillingSource ([IO.File]::ReadAllText($grillingSource) + "`nReviewed replacement.`n")
$beforeAdoptionPreview = Get-Snapshot $adoptTarget
$adoptionPreview = @(& $installer -TargetRoot $adoptTarget -OverlayPath $overlayPath -AdoptionFile $adoptionPath)
Assert-True ((Get-Snapshot $adoptTarget) -ceq $beforeAdoptionPreview) 'Adoption preview wrote files.'
Assert-True (@($adoptionPreview | Where-Object { $_.PSObject.Properties['Action'] -and $_.Action -eq 'AdoptAndUpdate' }).Count -eq 1) 'Adoption did not disclose replacement.'
& $installer -TargetRoot $adoptTarget -OverlayPath $overlayPath -AdoptionFile $adoptionPath -Apply | Out-Null
Assert-True ([IO.File]::ReadAllText($adoptPath) -ceq [IO.File]::ReadAllText($grillingSource)) 'Reviewed adoption failed.'
$checks.Add('Initial adoption requires reviewed hashes, discloses replacement and defaults to read-only')

$invalidAdoption = Join-Path $testRoot 'private/invalid-adoption.json'
Set-FixtureText $invalidAdoption '{"files":[{"path":"config.toml","sha256":"0000000000000000000000000000000000000000000000000000000000000000"}]}'
$blankTarget = Join-Path $testRoot 'blank/.codex'
Assert-Refused { & $installer -TargetRoot $blankTarget -OverlayPath $overlayPath -AdoptionFile $invalidAdoption -Apply } 'Invalid inventory' $blankTarget
$absentAdoption = Join-Path $testRoot 'private/absent-adoption.json'
Set-FixtureText $absentAdoption (ConvertTo-Json -InputObject @{ files = @($adoptionEntry) } -Depth 4)
Assert-Refused { & $installer -TargetRoot $blankTarget -OverlayPath $overlayPath -AdoptionFile $absentAdoption -Apply } 'Adoption expected an existing file' $blankTarget
Assert-Refused { & $installer -TargetRoot $portableRoot -OverlayPath $overlayPath -Apply } 'must not overlap' $portableRoot

$blockedTarget = Join-Path $testRoot 'blocked/.codex'
Set-FixtureText (Join-Path $blockedTarget 'skills') 'Unknown file blocks a destination directory'
Assert-Refused { & $installer -TargetRoot $blockedTarget -OverlayPath $overlayPath -Apply } 'Parent is not a directory' $blockedTarget
$blockedStateTarget = Join-Path $testRoot 'blocked-state/.codex'
Set-FixtureText (Join-Path $blockedStateTarget '.agent-standards') 'Unknown file blocks installer state'
Assert-Refused { & $installer -TargetRoot $blockedStateTarget -OverlayPath $overlayPath -Apply } 'Parent is not a directory' $blockedStateTarget

$junctionTarget = Join-Path $testRoot 'junction/.codex'
$junctionDestination = Join-Path $testRoot 'junction-destination'
[IO.Directory]::CreateDirectory($junctionTarget) | Out-Null
[IO.Directory]::CreateDirectory($junctionDestination) | Out-Null
$linkType = if ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop') { 'Junction' } else { 'SymbolicLink' }
New-Item -ItemType $linkType -Path (Join-Path $junctionTarget 'skills') -Target $junctionDestination | Out-Null
Assert-Refused { & $installer -TargetRoot $junctionTarget -OverlayPath $overlayPath -Apply } 'Refusing reparse point' $junctionTarget
Assert-True (@(Get-ChildItem -LiteralPath $junctionDestination -Force).Count -eq 0) 'Installer traversed a junction.'

$noOverlayTarget = Join-Path $testRoot 'no-overlay/.codex'
$noOverlayRun = @(& $installer -TargetRoot $noOverlayTarget -Apply)
Assert-True ([IO.File]::ReadAllText((Join-Path $noOverlayTarget 'AGENTS.md')) -ceq $expectedCodexPortable) 'Install without an overlay changed content.'
Assert-True (@($noOverlayRun | Where-Object { $_.PSObject.Properties['Overlay'] -and $_.Overlay -eq 'None' }).Count -eq 1) 'Missing default overlay was not reported.'
$checks.Add('A missing default overlay is optional and reported')

$duplicateEntry = @{ files = @($adoptionEntry, $adoptionEntry) }
Set-FixtureText $invalidAdoption (ConvertTo-Json -InputObject $duplicateEntry -Depth 4)
Assert-Refused { & $installer -TargetRoot $blankTarget -OverlayPath $overlayPath -AdoptionFile $invalidAdoption -Apply } 'Invalid inventory' $blankTarget

$portableTarget = Join-Path $testRoot 'portable-only/.codex'
& $installer -TargetRoot $portableTarget -PortableOnly -Apply | Out-Null
Assert-True ([IO.File]::ReadAllText((Join-Path $portableTarget 'AGENTS.md')) -ceq $expectedCodexPortable) 'Portable-only restore changed content.'
$checks.Add('Portable-only restore is explicit and works without an overlay')

Push-Location $testRoot
try {
    Assert-True ([Environment]::CurrentDirectory -ne $testRoot) 'Test needs the process directory to differ from the PowerShell location.'
    & $installer -TargetRoot 'relative/.codex' -OverlayPath 'private/AGENTS.overlay.md' -Apply | Out-Null
}
finally { Pop-Location }
Assert-True ([IO.File]::ReadAllText((Join-Path $testRoot 'relative/.codex/AGENTS.md')) -ceq $expectedGlobal) 'Relative paths did not resolve against the PowerShell location.'
$checks.Add('Relative paths resolve against the PowerShell location, not the process directory')

$statePath = Join-Path $targetRoot '.agent-standards/state.json'
$stateOriginal = [IO.File]::ReadAllText($statePath)
Set-FixtureText $statePath '{"version":1,"overlayRequired":true,"files":[]}'
Assert-Refused { & $installer -TargetRoot $targetRoot -OverlayPath $overlayPath -Apply } 'Unsupported or incomplete installer state'
Set-FixtureText $statePath $stateOriginal

& $installer -TargetRoot $targetRoot -OverlayPath $overlayPath -Apply | Out-Null
$finalRun = @(& $installer -TargetRoot $targetRoot -OverlayPath $overlayPath)
Assert-True (-not $finalRun[-1].StateChanged) 'Final restore is not converged.'
Assert-True (@($finalRun | Where-Object { $_.PSObject.Properties['Action'] -and $_.Action -ne 'Unchanged' }).Count -eq 0) 'Final restore has pending changes.'
$checks.Add('Final dry run confirms complete convergence')

$legacyPaths = @(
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
$engineeringPaths = @($expectedPaths | Where-Object {
    $_ -notmatch '^skills/(grill-me|handoff|teach|to-questionnaire|unslop|wait-what|writing-for-agents)/'
})
$upgradeCases = @(
    @{ Name = 'Nine-file'; Paths = $legacyPaths; Count = 9; AddedResource = 'skills/tdd/tests.md' }
    @{ Name = '62-file'; Paths = $engineeringPaths; Count = 62; AddedResource = 'skills/teach/MISSION-FORMAT.md' }
)
foreach ($upgradeCase in $upgradeCases) {
    $upgradeTarget = Join-Path $testRoot ($upgradeCase.Name + '/.codex')
    & $installer -TargetRoot $upgradeTarget -OverlayPath $overlayPath -Apply | Out-Null
    $upgradeStatePath = Join-Path $upgradeTarget '.agent-standards/state.json'
    $upgradeState = [IO.File]::ReadAllText($upgradeStatePath) | ConvertFrom-Json
    $addedEntries = @($upgradeState.files | Where-Object { $_.path -notin $upgradeCase.Paths })
    Assert-True ($addedEntries.Count -gt 0) 'Upgrade fixture has no added resources.'
    foreach ($entry in $addedEntries) { [IO.File]::Delete((Join-Path $upgradeTarget $entry.path)) }
    $upgradeState.files = @($upgradeState.files | Where-Object { $_.path -in $upgradeCase.Paths })
    Assert-True ($upgradeState.files.Count -eq $upgradeCase.Count) 'Upgrade fixture has the wrong baseline size.'
    Set-FixtureText $upgradeStatePath (ConvertTo-Json -InputObject $upgradeState -Depth 5)
    $beforeUpgradePreview = Get-Snapshot $upgradeTarget
    $upgradePreview = @(& $installer -TargetRoot $upgradeTarget -OverlayPath $overlayPath)
    Assert-True ((Get-Snapshot $upgradeTarget) -ceq $beforeUpgradePreview) 'Upgrade preview modified the target.'
    Assert-True (@($upgradePreview | Where-Object { $_.PSObject.Properties['Action'] -and $_.Action -eq 'Create' }).Count -eq $addedEntries.Count) 'Upgrade preview did not plan every new resource.'
    $checks.Add("$($upgradeCase.Name) baseline upgrade previews all additions without writes")

    $upgradeGlobalPath = Join-Path $upgradeTarget 'AGENTS.md'
    $upgradeGlobalOriginal = [IO.File]::ReadAllText($upgradeGlobalPath)
    Set-FixtureText $upgradeGlobalPath ($upgradeGlobalOriginal + "`nIndependent legacy edit.`n")
    Assert-Refused { & $installer -TargetRoot $upgradeTarget -OverlayPath $overlayPath -Apply } 'Installed drift' $upgradeTarget
    Set-FixtureText $upgradeGlobalPath $upgradeGlobalOriginal

    $addedResourcePath = Join-Path $upgradeTarget $upgradeCase.AddedResource
    Set-FixtureText $addedResourcePath 'Unowned resource that must survive'
    Assert-Refused { & $installer -TargetRoot $upgradeTarget -OverlayPath $overlayPath -Apply } 'Newly managed destination' $upgradeTarget
    [IO.File]::Delete($addedResourcePath)

    & $installer -TargetRoot $upgradeTarget -OverlayPath $overlayPath -Apply | Out-Null
    foreach ($relativePath in $expectedPaths) {
        $referenceHash = (Get-FileHash -LiteralPath (Join-Path $targetRoot $relativePath) -Algorithm SHA256).Hash
        $upgradedHash = (Get-FileHash -LiteralPath (Join-Path $upgradeTarget $relativePath) -Algorithm SHA256).Hash
        Assert-True ($upgradedHash -ceq $referenceHash) "Upgrade differs from clean restore at '$relativePath'."
    }
    $beforeUpgradeRepeat = Get-Snapshot $upgradeTarget
    & $installer -TargetRoot $upgradeTarget -OverlayPath $overlayPath -Apply | Out-Null
    Assert-True ((Get-Snapshot $upgradeTarget) -ceq $beforeUpgradeRepeat) 'Repeated upgrade changed bytes or timestamps.'
    $checks.Add("$($upgradeCase.Name) baseline upgrades converge with clean restore and remain idempotent")

    $addedResourceOriginal = [IO.File]::ReadAllText($addedResourcePath)
    Set-FixtureText $addedResourcePath ($addedResourceOriginal + "`nIndependent imported resource edit.`n")
    Assert-Refused { & $installer -TargetRoot $upgradeTarget -OverlayPath $overlayPath -Apply } 'Installed drift' $upgradeTarget
    [IO.File]::Delete($addedResourcePath)
    Assert-Refused { & $installer -TargetRoot $upgradeTarget -OverlayPath $overlayPath -Apply } 'Installed drift' $upgradeTarget
    Set-FixtureText $addedResourcePath $addedResourceOriginal

    $upgradedStateOriginal = [IO.File]::ReadAllText($upgradeStatePath)
    $upgradedState = $upgradedStateOriginal | ConvertFrom-Json
    $upgradedState.files += [pscustomobject]@{ path = 'skills/../config.toml'; sha256 = ('0' * 64) }
    Set-FixtureText $upgradeStatePath (ConvertTo-Json -InputObject $upgradedState -Depth 5)
    Assert-Refused { & $installer -TargetRoot $upgradeTarget -OverlayPath $overlayPath -Apply } 'Invalid inventory' $upgradeTarget
    Set-FixtureText $upgradeStatePath $upgradedStateOriginal
}

$report = [ordered]@{
    passed = $checks.Count
    checks = @($checks.ToArray())
    installerSha256 = (Get-FileHash -LiteralPath (Join-Path $repositoryRoot 'src/Install-AgentStandards.ps1') -Algorithm SHA256).Hash
    testsSha256 = (Get-FileHash -LiteralPath $PSCommandPath -Algorithm SHA256).Hash
    artifacts = $testRoot
}
$reportPath = Join-Path $testRoot 'results.json'
Set-FixtureText $reportPath (ConvertTo-Json -InputObject $report -Depth 5)
$checks | ForEach-Object { Write-Output "PASS $_" }
Write-Output "Passed $($checks.Count) checks. Evidence: $reportPath"
