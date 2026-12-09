# Agent standards

Portable personal agent instructions and skills. Start with [the global standards](src/portable/AGENTS.md); [the PowerShell installer](src/Install-AgentStandards.ps1) is the explicit file allowlist. It manages only those files and `.agent-standards/state.json` beneath the target. It never copies the rest of `.codex`, deletes files, runs Git, or installs system skills.

## Edit and install

Edit `src/portable/AGENTS.md` or the skill folders under [src/portable/skills/](src/portable/skills/), including their existing UI metadata and supporting resources. Installed copies are outputs, not the source. Run from this checkout in PowerShell:

```powershell
./src/Install-AgentStandards.ps1
./src/Install-AgentStandards.ps1 -Apply
```

The default is a read-only dry run. `-Apply` is required for every write. The default destination is the current user's `.codex`; `-TargetRoot` supports an isolated restore. Every run preflights all managed files against the last installed SHA-256 baseline, even when an installed edit happens to match the new source. Independent edits or deletions are refused without writing anything. Compare and reconcile them explicitly at source; there is no force, reverse-sync, auto-adopt or delete option. Back up any independent work before manually restoring an installed baseline. Failed/interrupted writes may require that same explicit reconciliation; installation is not transactional.

Existing nine-file and 62-file engineering baselines can upgrade without resetting state: recorded files must still match their hashes, and newly managed paths must be absent. A collision at a newly managed path refuses the entire run. Preserve that file outside the managed path and reconcile any intended changes at source before retrying; do not delete installer state to bypass ownership checks.

## Imported upstream skills

Missing skill folders were imported from Matt Pocock's [engineering](https://github.com/mattpocock/skills/tree/9169c92c5e536f285f006f878095963b4afc675e/skills/engineering) and [productivity](https://github.com/mattpocock/skills/tree/9169c92c5e536f285f006f878095963b4afc675e/skills/productivity) collections at revision `9169c92c5e536f285f006f878095963b4afc675e`, with their supporting files and invocation policies unchanged. That revision was upstream `main` when productivity was imported. The installer allowlist identifies the imported paths. The upstream [MIT license](src/portable/skills/MATT-POCOCK-LICENSE) travels with installations; the [PR skill's credits](src/portable/skills/pr/CREDITS.md) retain its additional attribution. No content outside those collections was imported apart from that license; collection-level READMEs are not installed.

The existing [domain-modeling](src/portable/skills/domain-modeling/SKILL.md), [grill-with-docs](src/portable/skills/grill-with-docs/SKILL.md), [wayfinder](src/portable/skills/wayfinder/SKILL.md), and [grilling](src/portable/skills/grilling/SKILL.md) folders were preserved instead of replaced by their upstream namesakes. The local-only [review-readiness](src/portable/skills/review-readiness/SKILL.md) folder was also preserved. The imported [grill-me](src/portable/skills/grill-me/SKILL.md) alias therefore routes to local grilling, not upstream grilling; its upstream invocation policy is unchanged.

These are upstream workflow references, not a change to global or machine-local rules. The productivity import supplies `handoff` and `writing-for-agents`, which engineering skills reference. Some skills still assume tools, tracker configuration or documentation conventions that local skills do not require; importing them does not provision those tools or configure a tracker. Bash templates remain portable source resources; the installer does not execute them, and this device's PowerShell-only restriction still applies.

## Local rules and clean restore

`.local/AGENTS.overlay.md` is ignored and appended to the installed global instructions. On this managed device it preserves the PowerShell-only and no-local-Python/Databricks restrictions and exact model routing/consultation rules. Those machine-specific rules are **not portable**. Back up the overlay separately in an approved local location; a source checkout alone cannot restore them. Portable communication, Git, workflow, code, documentation, data and layout rules remain in source.

On a clean machine, restore the overlay separately, then preview and explicitly apply:

```powershell
./src/Install-AgentStandards.ps1 -TargetRoot C:/restore/.codex -OverlayPath C:/private/AGENTS.overlay.md
./src/Install-AgentStandards.ps1 -TargetRoot C:/restore/.codex -OverlayPath C:/private/AGENTS.overlay.md -Apply
```

Use `-PortableOnly` explicitly only on a machine that needs no local rules. An existing overlay-required baseline cannot be downgraded that way. Missing overlays fail closed. No configuration, credentials, sessions, memories, logs, databases, bundled system skills or other runtime files are portable or managed here.

## First adoption of an existing installation

Existing files are unowned until reviewed, even if they already match source. Compare every collision with the intended source and overlay. Supply `-AdoptionFile` pointing to a separately reviewed JSON inventory of the exact current bytes, then preview and apply. The schema is `{"files":[{"path":"AGENTS.md","sha256":"<64 hexadecimal characters>"}]}`; include each existing allowlisted file. Obtain hashes with `Get-FileHash -Algorithm SHA256`. A stale hash, absent expected file, unknown path or existing baseline refuses adoption. Adoption authorizes installing the reviewed source over those exact bytes; it does not import installed changes. Keep this inventory under ignored `.local/`, not in the portable source. Do not remove installer state to bypass drift checks.

## Installer checks

Run `./tests/Install-AgentStandards.Tests.ps1` in PowerShell. It uses isolated temporary directories and verifies dry-run safety, clean restore with a separately restored overlay, idempotency, explicit adoption, drift refusal, allowlist isolation, nine-file and 62-file baseline upgrades and source-to-install convergence. No Python, Databricks CLI, external test packages or network access are needed.
