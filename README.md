# Agent standards

Portable personal agent instructions and skills. Start with [the global standards](src/portable/AGENTS.md); [the PowerShell installer](src/Install-AgentStandards.ps1) installs them, followed by the selected harness's section from `src/harness/<harness>.md` when one exists, plus every file under `src/portable/skills/<category>/<skill>/`. [Codex](src/harness/codex.md) adds its work-routing rules. It manages only those files and `.agent-standards/state.json` beneath the target. It never copies the rest of `.codex`, runs Git, or installs system skills. It deletes only files it installed whose source has left the catalog.

## Edit and install

Edit [the global standards](src/portable/AGENTS.md) or the skill folders under [engineering](src/portable/skills/engineering/) and [productivity](src/portable/skills/productivity/), including their existing UI metadata and supporting resources. Installed copies are outputs, not the source. Run from this checkout in PowerShell:

```powershell
./src/Install-AgentStandards.ps1
./src/Install-AgentStandards.ps1 -Apply
```

The default is a read-only dry run. `-Apply` is required for every write. The default destination is the current user's `.codex`; `-TargetRoot` supports an isolated restore. Every run preflights all managed files against the last installed SHA-256 baseline, even when an installed edit happens to match the new source. Independent edits or deletions are refused without writing anything. Compare and reconcile them explicitly at source; there is no force, reverse-sync or auto-adopt option. When a source file leaves the catalog, the installer deletes its installed copy if the hash still matches the baseline, then removes skill folders left empty; an edited copy refuses the run. Back up any independent work before manually restoring an installed baseline. Failed/interrupted writes may require that same explicit reconciliation; installation is not transactional.

The categories organize source only. Every file in `skills/<category>/<skill>/` installs to `skills/<skill>/`, and existing state keys and hashes still match, so regrouping source requires no baseline reset or adoption. The installer refuses a skill name used in two categories, a skill folder without `SKILL.md`, and any file outside a skill folder except a `*-LICENSE` file at the skills root. Skill contents and global-instruction links still target that flat installed layout, so cross-skill relative links may not resolve in the grouped source tree. Use the source links here to browse it. The shared upstream license remains at the skills root.

### GitHub Copilot

Pass `-Harness Copilot` to install the same standards for the Copilot harness (VS Code, Copilot CLI and the Copilot app). The default destination becomes the current user's `.copilot`; the global standards plus any overlay are written to `copilot-instructions.md`, Copilot's user-level counterpart to Codex's `AGENTS.md`. Skills install to the same flat `skills/<name>/` layout. `agents/openai.yaml` is Codex UI metadata and is not installed; Copilot reads invocation policy from `SKILL.md` frontmatter instead, so every skill with `allow_implicit_invocation: false` must also declare `disable-model-invocation: true`. The installer checks enforce that parity.

```powershell
./src/Install-AgentStandards.ps1 -Harness Copilot
./src/Install-AgentStandards.ps1 -Harness Copilot -Apply
```

Each harness keeps its own state under its own target root and refuses a target whose baseline belongs to the other harness. Other files under `.copilot/instructions/` and `.copilot/skills/` are unmanaged and still load alongside these; keep their rules compatible. Start a new session after installing; running sessions do not reload instructions.

Existing nine-file and 62-file engineering baselines can upgrade without resetting state: recorded files must still match their hashes, and newly managed paths must be absent. A collision at a newly managed path refuses the entire run. Preserve that file outside the managed path and reconcile any intended changes at source before retrying; do not delete installer state to bypass ownership checks.

## Imported upstream skills

Missing skill folders were imported from Matt Pocock's [engineering](https://github.com/mattpocock/skills/tree/9169c92c5e536f285f006f878095963b4afc675e/skills/engineering) and [productivity](https://github.com/mattpocock/skills/tree/9169c92c5e536f285f006f878095963b4afc675e/skills/productivity) collections at revision `9169c92c5e536f285f006f878095963b4afc675e`, with their supporting files and invocation policies unchanged. That revision was upstream `main` when productivity was imported. The upstream commit identifies the imported paths. The upstream [MIT license](src/portable/skills/MATT-POCOCK-LICENSE) travels with installations; the [PR skill's credits](src/portable/skills/engineering/pr/CREDITS.md) retain its additional attribution. No content outside those collections was imported apart from that license; collection-level READMEs are not installed.

The existing [domain-modeling](src/portable/skills/engineering/domain-modeling/SKILL.md), [grill-with-docs](src/portable/skills/engineering/grill-with-docs/SKILL.md), and [wayfinder](src/portable/skills/engineering/wayfinder/SKILL.md) folders live under engineering, alongside local-only [review-readiness](src/portable/skills/engineering/review-readiness/SKILL.md). General-purpose [grilling](src/portable/skills/productivity/grilling/SKILL.md) lives under productivity. Their contents were preserved instead of replaced by upstream namesakes. The imported [grill-me](src/portable/skills/productivity/grill-me/SKILL.md) alias therefore routes to local grilling, not upstream grilling; its upstream invocation policy is unchanged.

These are upstream workflow references, not a change to global or harness-specific rules. The productivity import supplies `handoff` and `writing-for-agents`, which engineering skills reference. Some skills still assume tools, tracker configuration or documentation conventions that local skills do not require; importing them does not provision those tools or configure a tracker. Bash templates remain portable source resources; the installer does not execute them.

[Unslop](src/portable/skills/productivity/unslop/SKILL.md) comes from Lauren Tan's pstack plugin in [`cursor/plugins`](https://github.com/cursor/plugins/tree/2f87c854fe3e2fcda44ca86b46ede35aad3c46b7/pstack/skills/unslop) at revision `2f87c854fe3e2fcda44ca86b46ede35aad3c46b7`, unchanged. Its [MIT license](src/portable/skills/productivity/unslop/LICENSE) installs with the skill. The local `agents/openai.yaml` mirrors its upstream `disable-model-invocation: true` for Codex.

## Local rules and clean restore

`.local/AGENTS.overlay.md` is optional, ignored by Git, and appended to the installed global instructions when present. Machine-specific rules cover only the restrictions on running Python and the Databricks CLI locally. Back up the overlay separately in an approved local location; a source checkout alone cannot restore it. Worker delegation and review routing are Codex-specific and live in [the Codex section](src/harness/codex.md). Communication, Git, code, documentation, data and layout rules remain in the shared standards.

On a clean machine, optionally restore the overlay separately, then preview and explicitly apply:

```powershell
./src/Install-AgentStandards.ps1 -TargetRoot C:/restore/.codex -OverlayPath C:/private/AGENTS.overlay.md
./src/Install-AgentStandards.ps1 -TargetRoot C:/restore/.codex -OverlayPath C:/private/AGENTS.overlay.md -Apply
```

Without `-OverlayPath`, the default overlay is used if it exists; otherwise the portable standards install alone and the run reports `Overlay: None`. An explicit `-OverlayPath` that does not exist is refused. `-PortableOnly` skips the overlay even when the default exists. Dropping a previously installed overlay shows as an `AGENTS.md` update in the preview. No configuration, credentials, sessions, memories, logs, databases, bundled system skills or other runtime files are portable or managed here.

## First adoption of an existing installation

Existing files are unowned until reviewed, even if they already match source. Compare every collision with the intended source and overlay. Supply `-AdoptionFile` pointing to a separately reviewed JSON inventory of the exact current bytes, then preview and apply. The schema is `{"files":[{"path":"AGENTS.md","sha256":"<64 hexadecimal characters>"}]}`; include each existing managed file. Obtain hashes with `Get-FileHash -Algorithm SHA256`. A stale hash, absent expected file, unknown path or existing baseline refuses adoption. Adoption authorizes installing the reviewed source over those exact bytes; it does not import installed changes. Keep this inventory under ignored `.local/`, not in the portable source. Do not remove installer state to bypass drift checks.

## Installer checks

Run `./tests/Install-AgentStandards.Tests.ps1` in PowerShell. It uses isolated temporary directories and verifies dry-run safety, grouped-source mapping to flat installed paths and state hashes, Copilot harness layout and invocation-policy parity, clean restore with or without a separately restored overlay, idempotency, explicit adoption, drift refusal, catalog discovery and removal of retired files, isolation of unmanaged files, nine-file and 62-file baseline upgrades and source-to-install convergence. No Python, Databricks CLI, external test packages or network access are needed.
