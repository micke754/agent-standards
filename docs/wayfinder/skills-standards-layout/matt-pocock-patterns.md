# Patterns from Matt Pocock's skills repository

This research supports the decision about organizing this repository's shared skills, personal standards, and Codex/Copilot-specific instructions. Retire this discovery document once its useful decisions have been incorporated into maintained sources.

## Evidence and limits

Inspected upstream `main` at revision [`1fffdf0c54d934d4cde43044cdf7477ec5284dfd`](https://github.com/mattpocock/skills/tree/1fffdf0c54d934d4cde43044cdf7477ec5284dfd). All upstream links below are pinned to that revision. Compared its source and documentation with this checkout's current, uncommitted installer and skill organization. This is repository research: no plugins were installed, no upstream scripts were executed, and no cross-harness behavior was tested. No Fusion-specific integration guidance was found in the reviewed upstream material; recommendations about that boundary remain our application of the patterns.

## Findings and applications

### 1. Keep skills composable and put harness policy at the harness boundary

**Observed:** The [upstream README](https://github.com/mattpocock/skills/blob/1fffdf0c54d934d4cde43044cdf7477ec5284dfd/README.md) describes small, adaptable, composable skills. Its [scope policy](https://github.com/mattpocock/skills/blob/1fffdf0c54d934d4cde43044cdf7477ec5284dfd/SCOPE.md) excludes harness-specific branches from the general collection and directs personal changes to local instructions or an editable fork. Its [recursion decision](https://github.com/mattpocock/skills/blob/1fffdf0c54d934d4cde43044cdf7477ec5284dfd/.out-of-scope/subagent-recursion.md) assigns tool reach and nesting limits to the harness rather than repeating leaf-agent guards in skills.

**Application:** Keep shared skill bodies as the default. Assemble shared personal standards with only the selected harness's routing instructions and applicable device rules. Configure enforceable nesting/tool limits in the host when supported. Reserve a harness-specific skill replacement for an actual behavioral incompatibility, and select exactly one version before installation. This supports the proposed separation of harness instructions, but argues against immediately copying the whole skill collection per harness.

**Qualification:** Upstream's scope is a policy for accepting contributions, not evidence that every workflow already works in every harness. Capability-dependent workflows still need local verification.

### 2. Curate the installed set explicitly; folders alone do not define a release

**Observed:** The [maintainer instructions](https://github.com/mattpocock/skills/blob/1fffdf0c54d934d4cde43044cdf7477ec5284dfd/CLAUDE.md) distinguish promoted engineering/productivity skills from experimental, miscellaneous, and deprecated material. The [plugin manifest](https://github.com/mattpocock/skills/blob/1fffdf0c54d934d4cde43044cdf7477ec5284dfd/.claude-plugin/plugin.json) explicitly enumerates 27 promoted skill directories. Experimental skills can be public without shipping in the plugin.

**Application:** Preserve the explicit selection in [our installer](../../../src/Install-AgentStandards.ps1). If selection expands to multiple harness variants or distribution formats, move the curated catalog into one small manifest and derive those outputs from it. Record source path, destination name, origin/revision, and any selected harness replacement there rather than maintaining competing allowlists. Add lifecycle states only when we have actual experimental or retired skills; do not scaffold empty buckets.

**Difference:** Upstream maintains some catalog information in several places. A generated catalog is our recommendation, not an existing upstream feature.

### 3. Choose between managed upstream subscriptions and editable local ownership

**Observed:** The [installation guidance](https://github.com/mattpocock/skills/blob/1fffdf0c54d934d4cde43044cdf7477ec5284dfd/README.md#installation-30-second-setup) distinguishes automatically updated plugin installs from editable copies installed with skills.sh. It explicitly warns against installing both for one agent because that duplicates skills. [ADR 0002 and its dated updates](https://github.com/mattpocock/skills/blob/1fffdf0c54d934d4cde43044cdf7477ec5284dfd/.agents/adr/0002-ship-as-a-claude-code-plugin.md) explain the cross-harness manifest evolution and now document a shared plugin route for several harnesses.

**Application:** Keep locally adapted skills under this repository's ownership and reviewed updates. Preserve each import's upstream revision and the reason for local divergence; the current [README provenance section](../../../README.md#imported-upstream-skills) provides a starting point. For an untouched collection, a managed upstream plugin is an alternative worth evaluating, but it should replace the corresponding copied install, not sit beside it under the same skill names. Plugin packaging would not, by itself, replace installation of our personal global standards and machine rules.

**Qualification:** These are upstream's documented install routes, not independently tested compatibility guarantees for our installed client versions. The [canonical installation reference](https://github.com/mattpocock/skills/blob/1fffdf0c54d934d4cde43044cdf7477ec5284dfd/.agents/install-block.md) explicitly says its Copilot auto-update settings entry follows the documented schema but has not been run. An auto-update subscription is a different maintenance policy from this repository's reviewed, hash-protected installation.

### 4. Make invocation policy part of the design and validate dependencies against it

**Observed:** The [invocation reference](https://github.com/mattpocock/skills/blob/1fffdf0c54d934d4cde43044cdf7477ec5284dfd/.agents/invocation.md) distinguishes human-invoked workflows from skills a model can reach autonomously. It pairs `disable-model-invocation: true` with Codex's `policy.allow_implicit_invocation: false`, and prohibits a workflow from programmatically invoking a human-only skill. The router helps the human choose workflows rather than silently invoking them.

**Application:** Retain and extend the invocation-parity checks in [our installer tests](../../../tests/Install-AgentStandards.Tests.ps1). Check that dependencies refer to installed, model-reachable skills and that source/harness selection does not remove a required dependency. Keep consequential workflow initiation under user control without adding instructions that negate information already shown to the model.

**Important revision to the earlier review:** The same upstream reference deliberately prescribes literal "Call the Skill tool" wording, claiming it improves invocation reliability over slash-command prose. That wording is intentional, not an accidental leftover. It still needs verification against the actual Copilot tool interface; do not mechanically replace it throughout the collection without observing a failure or testing a host adapter.

### 5. Separate repository-maintenance instructions from installed personal standards

**Observed:** Upstream's [maintainer instructions](https://github.com/mattpocock/skills/blob/1fffdf0c54d934d4cde43044cdf7477ec5284dfd/CLAUDE.md) cover catalog consistency, documentation, invocation metadata, and local development. Its root `AGENTS.md` is a symlink to that file in the Git tree. These rules describe how to work on the skills repository; the [plugin manifest](https://github.com/mattpocock/skills/blob/1fffdf0c54d934d4cde43044cdf7477ec5284dfd/.claude-plugin/plugin.json) separately selects the skill directories it exposes.

**Application:** Keep this repository's own maintenance guidance distinct from the personal standards it installs into other workspaces. Repository-maintenance pointers can explain catalog editing and validation without adding those concerns to every future coding session. There is no demonstrated need to split skills and personal standards into separate Git repositories now; their deployment boundaries can be explicit inside one repository.

**Difference:** Upstream does not demonstrate the proposed shared-standards-plus-harness-fragments assembly scheme. That remains our design for our additional requirements.

### 6. Validate the failure that affects installation

**Observed:** The [frontmatter checker](https://github.com/mattpocock/skills/blob/1fffdf0c54d934d4cde43044cdf7477ec5284dfd/scripts/check-frontmatter.mjs) parses every skill with strict YAML parsing and unique-key checking, then requires nonempty string `name` and `description` values. Its comment ties the check to skills being skipped by an installer. The [check workflow](https://github.com/mattpocock/skills/blob/1fffdf0c54d934d4cde43044cdf7477ec5284dfd/.github/workflows/check.yml) runs it on pull requests and pushes to main.

**Application:** Add frontmatter parsing and selected-catalog consistency checks alongside our existing installation/drift tests. Useful acceptance checks include unique installed names, existing source paths, invocation-policy parity, and one selected skill version per harness. Use a parser in an approved environment rather than assuming regular-expression matches prove valid YAML. Reuse an existing appropriate dependency or CI environment if available; this research does not justify introducing a local toolchain by itself.

**Limit:** The inspected upstream checker does not validate all cross-skill references, invocation parity, plugin membership, or actual model behavior. Those additional checks are proposed for us, not claims about upstream coverage.

### 7. Keep human navigation separate from agent execution instructions

**Observed:** Upstream's [documentation guide](https://github.com/mattpocock/skills/blob/1fffdf0c54d934d4cde43044cdf7477ec5284dfd/.agents/writing-docs.md) says human-facing pages explain what a skill does, when to use it, common questions, observable success, and neighboring workflows. They are explicitly not copies of skill steps. Its [setup-dependency ADR](https://github.com/mattpocock/skills/blob/1fffdf0c54d934d4cde43044cdf7477ec5284dfd/.agents/adr/0001-explicit-setup-pointer-only-for-hard-dependencies.md) distinguishes prerequisites that make output wrong when absent from optional references that merely improve it.

**Application:** Keep the top-level README as the human entry point and provide a concise skill index that distinguishes invocation modes and prerequisites. Point to existing authoritative material rather than importing a full mirrored documentation site. Keep setup requirements only where a missing tracker, mapping, or capability prevents correct execution. Preserve reasons for architectural choices in short decision records when they would otherwise be repeatedly rediscovered.

Upstream also keeps [one canonical installation wording](https://github.com/mattpocock/skills/blob/1fffdf0c54d934d4cde43044cdf7477ec5284dfd/.agents/install-block.md), then instructs maintainers to propagate it to published surfaces. Borrow the single-authority principle; our existing README can remain that authority while there is only one maintained installation guide. Additional files and manually synchronized copies are unnecessary at our scale.

## Practices to avoid copying directly

- The [local linking script](https://github.com/mattpocock/skills/blob/1fffdf0c54d934d4cde43044cdf7477ec5284dfd/scripts/link-skills.sh) explicitly calls itself a maintainer-only development tool. It uses Bash, replaces existing ordinary destination directories, and links experimental skills too. It is not a suitable replacement for our PowerShell-only, drift-refusing installer.
- Auto-updates are useful for unmodified subscriptions, but should not silently overwrite our reviewed local adaptations.
- The full public documentation and changeset/release apparatus serves a published collection. Adopt it only if we actually publish and version a bundle that needs it.
- Historical ADR paragraphs can be superseded. ADR 0002 originally deferred Codex support, then records that the constraint changed. Its statement that the marketplace has no version also differs from the current marketplace manifest. Prefer current source plus the latest applicable evidence when deciding what to emulate.
- Upstream explicitly [does not rename skills around harness command collisions](https://github.com/mattpocock/skills/blob/1fffdf0c54d934d4cde43044cdf7477ec5284dfd/.out-of-scope/harness-name-collisions.md). Namespaced invocation is an option in its documented plugin setup; resolution still needs checking in the chosen harness rather than assuming a universal namespace syntax.

## Recommended next design step

Keep one repository and the proposed shared/harness/device instruction separation. Keep most skills shared. Define a single curated install catalog with provenance before adding another packaging format. Extend the existing checks to cover metadata and selection. Trial one complete Codex install and one complete Copilot install in isolated destinations before considering a plugin distribution. For this research, only this discovery report was added; no installation, skill, or policy files were changed.
