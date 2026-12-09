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
$expectedPaths = @(Get-ChildItem -LiteralPath $portableRoot -File -Recurse | ForEach-Object {
    $_.FullName.Substring($portableRoot.Length + 1).Replace('\', '/')
})
$overlayText = "# Restored local rules`n`nUse PowerShell only; do not run Python or the Databricks CLI locally.`n`nKeep exact local worker models.`n"
Set-FixtureText $overlayPath $overlayText

Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixtureRoot '.local'))) 'Restored checkout unexpectedly contains local state.'
$preview = @(& $installer -TargetRoot $targetRoot -OverlayPath $overlayPath)
Assert-True (-not (Test-Path -LiteralPath $targetRoot)) 'Dry run created the target.'
Assert-True ($preview[-1].Mode -eq 'DryRun' -and @($preview | Where-Object { $_.PSObject.Properties['Action'] -and $_.Action -eq 'Create' }).Count -eq $expectedPaths.Count) 'Unexpected clean restore plan.'
$checks.Add('Clean restore dry run creates no files or directories')

& $installer -TargetRoot $targetRoot -OverlayPath $overlayPath -Apply | Out-Null
$expectedGlobal = [IO.File]::ReadAllText((Join-Path $portableRoot 'AGENTS.md')).TrimEnd() + "`n`n" + $overlayText.TrimEnd() + "`n"
Assert-True ([IO.File]::ReadAllText((Join-Path $targetRoot 'AGENTS.md')) -ceq $expectedGlobal) 'Clean restore lost the separate overlay.'
Assert-True (@(Get-ChildItem -LiteralPath $targetRoot -Recurse -File -Force).Count -eq ($expectedPaths.Count + 1)) 'Clean restore wrote unlisted files.'
foreach ($relativePath in $expectedPaths) {
    if ($relativePath -eq 'AGENTS.md') { continue }
    $sourceHash = (Get-FileHash -LiteralPath (Join-Path $portableRoot $relativePath) -Algorithm SHA256).Hash
    $installedHash = (Get-FileHash -LiteralPath (Join-Path $targetRoot $relativePath) -Algorithm SHA256).Hash
    Assert-True ($installedHash -ceq $sourceHash) "Clean restore changed '$relativePath'."
}
$checks.Add('Clean restore installs every source resource byte-for-byte plus state, preserving the separate overlay')

$beforeRepeat = Get-Snapshot $targetRoot
$repeat = @(& $installer -TargetRoot $targetRoot -OverlayPath $overlayPath -Apply)
Assert-True (-not $repeat[-1].StateChanged) 'Idempotent apply rewrote state.'
Assert-True ((Get-Snapshot $targetRoot) -ceq $beforeRepeat) 'Idempotent apply changed bytes or timestamps.'
$checks.Add('Repeated apply preserves all bytes and timestamps')

$domainSource = Join-Path $portableRoot 'skills/domain-modeling/SKILL.md'
$domainInstalled = Join-Path $targetRoot 'skills/domain-modeling/SKILL.md'
$domainOriginal = [IO.File]::ReadAllText($domainSource)
Set-FixtureText $domainSource ($domainOriginal + "`nSource evolution.`n")
Set-FixtureText (Join-Path $portableRoot 'skills/domain-modeling/secret.txt') 'Not allowlisted'
$unmanagedPaths = @('config.toml', 'sessions/keep.json', 'skills/domain-modeling/personal.txt', '.agent-standards/keep.txt')
foreach ($unmanagedPath in $unmanagedPaths) { Set-FixtureText (Join-Path $targetRoot $unmanagedPath) 'Unmanaged content' }
$unmanagedBefore = $unmanagedPaths | ForEach-Object { (Get-FileHash -LiteralPath (Join-Path $targetRoot $_) -Algorithm SHA256).Hash }
& $installer -TargetRoot $targetRoot -OverlayPath $overlayPath -Apply | Out-Null
Assert-True ([IO.File]::ReadAllText($domainInstalled) -ceq [IO.File]::ReadAllText($domainSource)) 'Source failed to converge.'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $targetRoot 'skills/domain-modeling/secret.txt'))) 'Unlisted source was installed.'
$unmanagedAfter = $unmanagedPaths | ForEach-Object { (Get-FileHash -LiteralPath (Join-Path $targetRoot $_) -Algorithm SHA256).Hash }
Assert-True (($unmanagedBefore -join ',') -ceq ($unmanagedAfter -join ',')) 'Unlisted runtime files changed.'
$checks.Add('Source convergence leaves unlisted source and runtime files untouched')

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

Assert-Refused { & $installer -TargetRoot $targetRoot -PortableOnly -Apply } 'refusing to remove active local rules'
Assert-Refused { & $installer -TargetRoot $targetRoot -OverlayPath (Join-Path $testRoot 'absent.md') -Apply } 'Local overlay missing'
Assert-Refused { & $installer -TargetRoot $targetRoot -OverlayPath $overlayPath -AdoptionFile (Join-Path $testRoot 'absent.json') -Apply } 'only for initial adoption'

$adoptTarget = Join-Path $testRoot 'adoption/.codex'
$adoptPath = Join-Path $adoptTarget 'skills/grilling/SKILL.md'
$grillingSource = Join-Path $portableRoot 'skills/grilling/SKILL.md'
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
New-Item -ItemType Junction -Path (Join-Path $junctionTarget 'skills') -Target $junctionDestination | Out-Null
Assert-Refused { & $installer -TargetRoot $junctionTarget -OverlayPath $overlayPath -Apply } 'Refusing reparse point' $junctionTarget
Assert-True (@(Get-ChildItem -LiteralPath $junctionDestination -Force).Count -eq 0) 'Installer traversed a junction.'

Assert-Refused { & $installer -TargetRoot $blankTarget -Apply } 'Local overlay missing' $blankTarget

$duplicateEntry = @{ files = @($adoptionEntry, $adoptionEntry) }
Set-FixtureText $invalidAdoption (ConvertTo-Json -InputObject $duplicateEntry -Depth 4)
Assert-Refused { & $installer -TargetRoot $blankTarget -OverlayPath $overlayPath -AdoptionFile $invalidAdoption -Apply } 'Invalid inventory' $blankTarget

$portableTarget = Join-Path $testRoot 'portable-only/.codex'
& $installer -TargetRoot $portableTarget -PortableOnly -Apply | Out-Null
Assert-True ([IO.File]::ReadAllText((Join-Path $portableTarget 'AGENTS.md')) -ceq [IO.File]::ReadAllText((Join-Path $portableRoot 'AGENTS.md'))) 'Portable-only restore changed content.'
$checks.Add('Portable-only restore is explicit and works without an overlay')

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
    $_ -notmatch '^skills/(grill-me|handoff|teach|to-questionnaire|wait-what|writing-for-agents)/'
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
    $upgradedState.files += [pscustomobject]@{ path = 'skills/unlisted/SKILL.md'; sha256 = ('0' * 64) }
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
