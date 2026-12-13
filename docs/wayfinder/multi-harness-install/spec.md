# Multi-harness install spec

Temporary discovery document. Retire it once the work below is merged and the README describes the result.

## Goal

One versioned catalog of instructions and skills that installs on Windows, macOS and Linux for four harnesses: Codex, GitHub Copilot, Claude Code and Pi. Each skill has one source in this repository. Each machine has one installed copy per discovery location, and no stale copy elsewhere can load conflicting instructions.

## Decisions

1. **Shared skills location.** Install every skill once to `~/.agents/skills/<name>/`. Codex, Copilot and Pi read it.
2. **Claude Code copy.** Claude Code does not read `~/.agents/skills`, so when Claude is selected the installer also copies the catalog to `~/.claude/skills/<name>/`. Copies, not links, because links on Windows need Developer Mode or a junction, and the installer refuses reparse points.
3. **Instruction files stay per harness.** No harness reads instructions from `~/.agents`. The installer writes one composed file per selected harness:

   | Harness | Instructions file |
   |---|---|
   | Codex | `~/.codex/AGENTS.md` |
   | Copilot | `~/.copilot/copilot-instructions.md` |
   | Claude Code | `~/.claude/CLAUDE.md` |
   | Pi | `~/.pi/agent/AGENTS.md` |

4. **Composed instructions.** Each instructions file is, in order: the shared standards (`src/portable/AGENTS.md`), the harness section (`src/harness/<harness>.md`, if present), the unslop rules read from the catalog's `unslop/SKILL.md` at install time, and the selected profile (`src/profiles/<name>.md`, if any).
5. **Unslop always on.** The full rules go into every instructions file, about 600 tokens per request in the cached part of the prompt. The skill stays in the catalog for `/unslop` refreshers and one-off rewrites. The rules have one source: the skill file.
6. **Profiles replace the overlay.** Machine-specific rules that are not secret live in `src/profiles/<name>.md` and are selected with `-Profile <name>`. The current overlay text becomes `src/profiles/work.md`. `.local/`, `-OverlayPath` and `-PortableOnly` are removed.
7. **Destructive cleanup of owned legacy copies.** The installer deletes skill files it previously installed to `~/.codex/skills/` and `~/.copilot/skills/`, so `~/.agents/skills` is the only copy those harnesses find.
8. **PowerShell 7 (`pwsh`) is the supported runtime** on all three operating systems. A later bash port runs the same process and shares its state; see [Install with bash](../../../README.md#install-with-bash).

## Instruction text changes

- Move "Work routing" out of `src/portable/AGENTS.md` into `src/harness/codex.md`. It describes Codex worker delegation.
- Replace the relative links to `skills/wayfinder/SKILL.md` and `skills/domain-modeling/SKILL.md` with the skill names. Installed instructions no longer sit next to the skills.
- Communication section:
  - Remove "Skip filler"; unslop rule 23 covers it.
  - Keep result-first order, evidence, uncertainty, safety warnings and "expand when asked".
  - Use the existing "Keep commands, identifiers and quoted errors exact" sentence as the unslop scope note, extended with "text the user asked to reproduce verbatim" and "an established file or project style wins".
  - Add: "A material uncertainty or safety warning is not a hedge; rule 24 does not remove it."
- Clean `src/portable/AGENTS.md` and the README so they follow the unslop rules, for example the em dash in "Work routing".

## Catalog changes

- Import `unslop` from `cursor/plugins` at `2f87c854fe3e2fcda44ca86b46ede35aad3c46b7` into `src/portable/skills/productivity/unslop/`, with an `agents/openai.yaml` setting `allow_implicit_invocation: false` and a credit for its MIT license.
- Replace the hand-written 77-entry allowlist with discovery: every file under `src/portable/skills/<category>/<skill>/` installs to `<skills root>/<skill>/`. The installer refuses duplicate skill names and files outside a skill folder, except `MATT-POCOCK-LICENSE`.
- Install `agents/openai.yaml` to every skills location. Codex uses it; the others ignore it.
- Keep the parity check: `allow_implicit_invocation: false` requires `disable-model-invocation: true`.
- `diagnosing-bugs` and `wizard` ship bash templates. Document that they need Git Bash or WSL on Windows. No PowerShell ports in this work.

## Installer behavior

### Parameters

```powershell
./src/Install-AgentStandards.ps1 -Harness Codex,Claude,Pi,Copilot [-Profile work] [-Apply]
```

- `-Harness` takes one or more names, or `All`. Default: `Codex`, matching today.
- `-Profile` takes a file name from `src/profiles/`. Default: none.
- `-AdoptionFile` stays, for first adoption of existing files.
- `-TargetRoot` is replaced by `-HomeRoot`, which defaults to the user's home and lets tests install into a temporary home.
- Harness folders respect `CODEX_HOME` and `PI_CODING_AGENT_DIR` when set. Claude Code's and Copilot's equivalent variables are to be confirmed during implementation.

### Targets and state

- One state file per target root: `~/.agents/.agent-standards/state.json` for shared skills, and `<harness dir>/.agent-standards/state.json` for each instructions file and the Claude skills copy.
- State version 2 records the files, their hashes, the harness and the profile.
- The current safety rules stay: dry run by default, hash baseline, refusal on drift, refusal on reparse points, no force option.
- A harness that is not selected is not touched, apart from the legacy cleanup below.

### Legacy cleanup

Runs when the old version 1 state exists in `~/.codex` or `~/.copilot`:

1. Delete a file only when it is listed in that state file and its hash still matches.
2. A listed file whose hash differs is copied to `~/.agent-standards-backup/<timestamp>/<original path>` and then deleted. The dry run lists it as `BackupAndDelete`.
3. Remove a skill folder only when it is empty afterwards. A folder holding unmanaged files stays, and the dry run reports it.
4. Never touch files outside that state file. `~/.codex/skills/.system/` is out of scope.
5. Instructions files (`AGENTS.md`, `copilot-instructions.md`) are not deleted; the new state file takes them over without adoption, because the old state already proves ownership.
6. After a successful run, rewrite the old state file to version 2 for its instructions file only.

The README's "never deletes files" statement changes to describe this rule.

### Cross-platform fixes

- Resolve user-supplied paths with `$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath` before `[IO.Path]::GetFullPath`.
- Add `.gitattributes` with `* text=auto eol=lf` so source hashes match on every operating system.
- Keep refusing reparse points. Report the OneDrive case with a message that names the folder and suggests a local path.

## Tests

- Install into a temporary home for each harness combination. Check the composed instructions, the shared skills, and the Claude copy.
- Legacy cleanup: matching files are deleted, drifted files are backed up then deleted, unmanaged files and `.system` survive, and the dry run writes nothing.
- Duplicate skill names and stray catalog files are refused.
- Profile switch shows as an instructions update.
- Junction test on Windows only; symlink test on macOS and Linux.
- Optional CI matrix: `windows-latest`, `macos-latest`, `ubuntu-latest` with `pwsh`.

## Manual checks after the first real install

- Copilot CLI 1.0.11 or later: `copilot skill list` shows each skill once.
- VS Code Copilot with Claude also selected: `/skills` shows each skill once. If it shows duplicates, add an installer warning for that combination.
- Codex lists each skill once, which confirms the cleanup of `~/.codex/skills`.

## Minimum harness versions

- Codex with personal `~/.agents/skills` support, merged in openai/codex#10437 (February 2026).
- Copilot CLI 1.0.11.
- Exact versions to be recorded in the README after the manual checks.

## Commit plan

Each commit leaves the tests passing.

1. `fix(installer): resolve relative paths in the PowerShell location` and `.gitattributes`.
2. `refactor(installer): discover the skill catalog instead of an allowlist`.
3. `feat(skills): import unslop`.
4. `docs(standards): make global instructions harness-neutral`: Codex section, Communication changes, link changes, unslop cleanup of the text.
5. `feat(installer): install to ~/.agents and compose instructions per harness`: multiple harnesses, Claude copy, unslop composition.
6. `feat(installer): replace the local overlay with profiles`.
7. `feat(installer): remove owned legacy skill copies`.
8. `test(installer): cover macOS and Linux`, plus optional CI.

## Sources

- Codex skill roots: [openai/codex loader.rs](https://github.com/openai/codex/blob/826b2182ed32b8534df1c44c2a82d8eeca094b58/codex-rs/core-skills/src/loader.rs), [openai/codex#10437](https://github.com/openai/codex/pull/10437).
- Copilot: [GitHub skills docs](https://docs.github.com/en/copilot/concepts/customizations/agent-skills), [copilot-cli#2161](https://github.com/github/copilot-cli/issues/2161), [VS Code skills docs](https://aka.ms/VSCode/AgentSkills).
- Cross-harness behavior: [agentskillimplementation.com](https://agentskillimplementation.com/guidance/using/).
- Pi: `/usr/lib/pi-coding-agent/docs/skills.md` and `configuration.md`.
