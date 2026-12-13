# Agent standards

Personal agent instructions and skills, versioned together and installed for Codex, GitHub Copilot, Claude Code and Pi on Windows, macOS and Linux.

Start with [the shared standards](src/portable/AGENTS.md). The skills live in [engineering](src/portable/skills/engineering/) and [productivity](src/portable/skills/productivity/). [The installer](src/Install-AgentStandards.ps1) builds each harness's instructions file and copies the skills to where the harnesses look. [A bash port](src/install-agent-standards.sh) does the same for machines without PowerShell. Installed copies are outputs: edit the source here and reinstall.

## What gets installed where

| Target | Folder | Installed files |
|---|---|---|
| Shared skills | `~/.agents` | `skills/<skill>/`, read by Codex, Copilot and Pi. With `-SharedInstructions`, also `AGENTS.md` |
| Codex | `~/.codex`, or `CODEX_HOME` | `AGENTS.md` |
| GitHub Copilot | `~/.copilot`, or `COPILOT_HOME` | `copilot-instructions.md` |
| Claude Code | `~/.claude`, or `CLAUDE_CONFIG_DIR` | `CLAUDE.md` and a copy of `skills/<skill>/`, because Claude Code does not read `~/.agents` |
| Pi | `~/.pi/agent`, or `PI_CODING_AGENT_DIR` | `AGENTS.md` |

Every harness gets the same instructions, with these parts in order:

1. [The shared standards](src/portable/AGENTS.md).
2. The writing rules, read from the [unslop skill](src/portable/skills/productivity/unslop/SKILL.md) at install time. The `unslop` skill also installs, so it can rewrite a specific text on request.
3. The selected profile, if any.

### Shared instructions on Omarchy

Omarchy keeps one instructions file at `~/.agents/AGENTS.md` and links each harness's instructions file to it. Its `omarchy agent instructions` command replaces a separate harness file with that link, so per-harness files do not survive there. On Omarchy, install with `-SharedInstructions`:

```powershell
./src/Install-AgentStandards.ps1 -Harness All -SharedInstructions -AdoptionFile .local/omarchy-adoption.json -Apply
```

The installer then writes `~/.agents/AGENTS.md` and no harness instructions files; Omarchy's links deliver it to each harness. Claude Code still gets its skills copy. The first run needs [adoption](#first-adoption-of-existing-files) of Omarchy's starter `~/.agents/AGENTS.md`, which holds only a comment. Without `-SharedInstructions`, a harness instructions file that is a link refuses the run with a hint. Switching an existing install to shared mode removes the harness instructions files it wrote, and refuses if you edited one.

Skills install flat: `src/portable/skills/<category>/<skill>/<file>` becomes `skills/<skill>/<file>`. Categories organize source only. The installer refuses a skill name used in two categories, a skill folder without `SKILL.md`, and any file outside a skill folder except a `*-LICENSE` file at the skills root. Cross-skill relative links target the flat installed layout, so they may not resolve in the source tree.

Codex reads invocation policy from `agents/openai.yaml`; the other harnesses read `SKILL.md` frontmatter. The installer refuses a skill whose `allow_implicit_invocation: false` and `disable-model-invocation: true` disagree.

## Install

Run from this checkout in PowerShell 7 (`pwsh`):

```powershell
./src/Install-AgentStandards.ps1 -Harness All
./src/Install-AgentStandards.ps1 -Harness All -Apply
```

`-Harness` takes `Codex`, `Copilot`, `Claude`, `Pi` or `All`, alone or as a list such as `-Harness Codex,Pi`. The default is `Codex`. Shared skills install on every run. Start a new session afterwards; running sessions do not reload instructions.

The default is a dry run that lists every planned `Create`, `Update`, `Remove` and `Unchanged` file. `-Apply` is required for every write. `-HomeRoot` installs into another folder instead of your home, for a test or an isolated restore; it ignores the harness environment variables.

### Install with bash

[`install-agent-standards.sh`](src/install-agent-standards.sh) runs the same process with bash 3.2 or later on macOS, Linux and Git Bash on Windows. It needs `jq`, and `sha256sum` or `shasum`. On Git Bash, install jq with `winget install jqlang.jq`.

```bash
./src/install-agent-standards.sh --harness all
./src/install-agent-standards.sh --harness all --profile work --apply
```

Each PowerShell parameter has a lowercase option: `--harness codex,pi`, `--home-root`, `--profile`, `--adoption-file`, `--shared-instructions` and `--apply`. The dry run prints a tab-separated table. Both installers read and write the same state, so either can run over an install made by the other. On Git Bash, the default home is `USERPROFILE`, the same folder the PowerShell installer uses.

## Ownership and safety

Each target keeps a SHA-256 baseline in `.agent-standards/state.json` and manages only the files listed there. The installer never copies configuration, credentials, sessions or logs, never runs Git, and never touches bundled system skills such as `~/.codex/skills/.system`.

- Every run plans all targets before writing any. An edited or deleted installed file refuses the whole run without writing anything. Compare it with source and reconcile at source; there is no force, reverse-sync or auto-adopt option.
- When a source file leaves the catalog, the installer deletes its installed copy if the hash still matches the baseline, then removes skill folders left empty. An edited copy refuses the run.
- Installs from before `~/.agents` kept skills in `~/.codex/skills` or `~/.copilot/skills`. The first run of this version removes those owned copies, so each harness finds one copy of each skill. An owned copy you edited is moved to `~/.agent-standards-backup/<UTC timestamp>/<target>/` first, and the dry run lists it as `BackupAndRemove`. Files you added there stay.
- A failed or interrupted write may need the same reconciliation; installation is not transactional. Do not delete installer state to get past a refusal.
- The installer refuses to write through a link or junction inside a target folder, including a target folder that is itself a link. Links above it, such as a symlinked home folder, are allowed. Source files must not be links inside this checkout.

Other files under `~/.copilot/instructions/`, `~/.claude/rules/` and similar folders are unmanaged and still load alongside these. Keep their rules compatible.

## Imported upstream skills

Missing skill folders were imported from Matt Pocock's [engineering](https://github.com/mattpocock/skills/tree/9169c92c5e536f285f006f878095963b4afc675e/skills/engineering) and [productivity](https://github.com/mattpocock/skills/tree/9169c92c5e536f285f006f878095963b4afc675e/skills/productivity) collections at revision `9169c92c5e536f285f006f878095963b4afc675e`, with their supporting files and invocation policies unchanged. That revision was upstream `main` when productivity was imported. The upstream commit identifies the imported paths. The upstream [MIT license](src/portable/skills/MATT-POCOCK-LICENSE) travels with installations; the [PR skill's credits](src/portable/skills/engineering/pr/CREDITS.md) retain its additional attribution. No content outside those collections was imported apart from that license; collection-level READMEs are not installed.

The existing [domain-modeling](src/portable/skills/engineering/domain-modeling/SKILL.md), [grill-with-docs](src/portable/skills/engineering/grill-with-docs/SKILL.md), and [wayfinder](src/portable/skills/engineering/wayfinder/SKILL.md) folders live under engineering, alongside local-only [review-readiness](src/portable/skills/engineering/review-readiness/SKILL.md). General-purpose [grilling](src/portable/skills/productivity/grilling/SKILL.md) lives under productivity. Their contents were preserved instead of replaced by upstream namesakes. The imported [grill-me](src/portable/skills/productivity/grill-me/SKILL.md) alias therefore routes to local grilling, not upstream grilling; its upstream invocation policy is unchanged.

These are upstream workflow references, not a change to global or harness-specific rules. The productivity import supplies `handoff` and `writing-for-agents`, which engineering skills reference. Some skills still assume tools, tracker configuration or documentation conventions that local skills do not require; importing them does not provision those tools or configure a tracker. Bash templates remain portable source resources; the installer does not execute them. On Windows, the templates in `diagnosing-bugs` and `wizard` need Git Bash or WSL.

[Unslop](src/portable/skills/productivity/unslop/SKILL.md) comes from Lauren Tan's pstack plugin in [`cursor/plugins`](https://github.com/cursor/plugins/tree/2f87c854fe3e2fcda44ca86b46ede35aad3c46b7/pstack/skills/unslop) at revision `2f87c854fe3e2fcda44ca86b46ede35aad3c46b7`, unchanged. Its [MIT license](src/portable/skills/productivity/unslop/LICENSE) installs with the skill. The local `agents/openai.yaml` mirrors its upstream `disable-model-invocation: true` for Codex.

## Profiles

A profile holds rules for one kind of machine, such as [work](src/profiles/work.md), which forbids running Python and the Databricks CLI locally. Profiles live in `src/profiles/<name>.md` and are versioned with everything else. Select one with `-Profile`; it goes at the end of every installed instructions file:

```powershell
./src/Install-AgentStandards.ps1 -Harness All -Profile work -Apply
```

Without `-Profile`, no profile is added. An unknown or empty profile is refused. Each target's state records its profile, and switching or dropping one shows as an instructions `Update` in the dry run. Profiles are committed to this repository, so keep secrets out of them.

## First adoption of existing files

The installer treats an existing file at a managed path as unowned, even if it matches source. A common case is an existing `~/.claude/CLAUDE.md`. Review it, then pass `-AdoptionFile` with a JSON inventory of its exact current bytes:

```json
{"files":[{"target":"claude","path":"CLAUDE.md","sha256":"<64 hexadecimal characters>"}]}
```

`target` is one of `agents`, `codex`, `copilot`, `claude` or `pi`, and `path` is relative to that target's folder. Get hashes with `Get-FileHash -Algorithm SHA256`, or `sha256sum` in bash. A stale hash, an absent file, an unknown path or a target that already has a baseline refuses adoption. Adoption allows the installer to replace those exact bytes; it does not import their content. Keep the inventory under ignored `.local/`.

## Installer checks

Run `./tests/Install-AgentStandards.Tests.ps1` in PowerShell 7. It installs into temporary home folders and checks the dry run, the composition of each instructions file, byte-for-byte skill copies, invocation-policy parity, idempotency, catalog discovery and removal, drift refusal across targets, profiles, adoption, path safety, state validation, and upgrades from earlier installs in `~/.codex` and `~/.copilot`. It needs no Python, Databricks CLI, external packages or network access.

`./tests/Install-AgentStandards.Parity.Tests.ps1` runs both installers on the same scenarios, each in its own temporary home. Both must refuse the same runs and, otherwise, plan the same actions and install the same bytes. It also runs each installer over the other's install. It needs bash and jq, and skips without them outside CI. [CI](.github/workflows/installer-tests.yml) runs both test scripts on Windows, macOS and Ubuntu.
