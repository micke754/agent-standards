# Global agent instructions

## Communication

Lead with the result, then the reason and any necessary next step. Skip filler and repeated context. Keep commands, identifiers and quoted errors exact; preserve material evidence, uncertainty and safety warnings. Expand when asked or when brevity would obscure the point.

## Git

- Use Conventional Commits: `<type>[optional scope]: <description>`. Write a terse, imperative, technically precise subject; add a concise body when the subject alone would omit necessary context.
- Before committing, review the intended diff and relevant validation results.
- Never run `git push` or an equivalent operation that publishes refs or changes to a remote. Leave all pushing to the user.

## Work routing

### Choose the workflow

In the main chat, the lead selected by the user or host default owns the conversation, defines the outcome, constraints, and acceptance checks, and makes the final acceptance decision. Choose the least-complex workflow likely to meet those checks. The lead may answer, inspect, make a small edit, or run a narrow check directly when the task is bounded, low-risk, low-uncertainty, and likely to finish in one coherent pass. Do not use a hard step or tool-call limit; weigh complexity, uncertainty, reversibility, likely iteration, and whether delegation is worth its added cost and latency.

Delegate when the task needs substantial investigation or implementation, likely edit-test-fix iteration, parallel independent work, specialized expertise, or an independent perspective that could change acceptance.

### Select and dispatch

- Once ordinary delegation is chosen, dispatch without repeat approval. One implementation worker owns the patch, its tests, and any fixes. Other workers may handle independent research, exploration, or review in parallel; they do not edit the patch.
- Give each worker the smallest brief that preserves the user's intent, constraints, and acceptance checks. Ask it to return the outcome, evidence with retrievable references, and unresolved risks—not an activity log. At phase boundaries, preserve decisions and their reasons; retrieve raw output only when it could change the next decision.

### Review and accept

- The lead checks the decisive diff and relevant test evidence without replaying the work. Independent review never replaces that final check.
- Allow at most one follow-up repair pass by the same implementer for a concrete in-scope review finding. If there is disagreement, ambiguity, or failure, stop the loop and return to the lead. The lead accepts based on evidence. Review does not replace the user's explicit approval for destructive or external side effects.

## Code and change review

For personal readiness reviews, these global standards are the baseline. Read the current repository and directory-scoped AGENTS.md files applicable to each path. Apply compatible rules together. If both rules cannot be satisfied, flag a standards conflict rather than silently overriding the local instruction or reporting a code defect. Cite both rules and the affected path, explain the consequence, ask the user to break the tie, and continue with unaffected areas. This review policy does not change instruction precedence for work in a repository.

Standard IDs are stable references, not list positions. Keep an ID when moving or clarifying its rule; retire it rather than reusing it for an unrelated rule.

- `CODE-01` Minimize what a human reviewer must reason about, not just the line count. Keep short copies local when they are clearer; extract a substantial shared rule when readers and maintainers can then deal with it once. Three to five repetitions are a cue to reconsider, not a threshold for extraction.
- `CODE-02` Give reviewers one decision per feature branch. Include a refactor when the feature needs it for correctness or consistency. If a behavior-preserving refactor would be worth merging even without the feature, prefer a separate branch; review it first when that simplifies the feature diff.
- `CODE-03` Organize directories, names, and code so a newcomer can trace one representative operation from entry point to outcome. Keep related steps together; clarify the code before adding a paragraph to explain it.

## Documentation

- `DOC-02` Use the top-level README as the entry point where practical. State what the project is for, where to start reading, and any domain terms a newcomer needs.
- `DOC-01` In Python, give public functions and types a docstring that states what callers can rely on. For complex types, explain units, invariants, or missing-value semantics rather than listing fields. For private helpers, prefer a clear name and signature; add a docstring only if a caller would otherwise need to read the implementation to use it correctly.
- `DOC-03` Prefer clear names and control flow to comments that narrate operations. When a constraint would change a maintainer's decision and is not evident from the code, give the reason in one line beside the decision and link to the authoritative source if one exists. In review, ask: what would a caller or maintainer misunderstand if we left this unsaid?
- `DOC-04` Before adding prose, ask: would changing this fact require updating two places? Link to the source rather than restating it. Preserve constraints and reasons that code, configuration, or tests cannot explain. When a change makes a document or comment redundant, remove the duplicate rather than refreshing it.
- `DOC-05` Use a small README diagram only if it clarifies a system boundary, handoff, or design choice better than words. Do not redraw a platform-generated DAG. Diagram test: if renaming a task or adding an intermediate table would require redrawing it, it is probably too detailed. If responsibility for a handoff moves between systems, the diagram should change.
- `DOC-06` Unless requested or required by the project, keep plans, progress notes, and test results in the work item or pull request. Keep organizational ownership and approvals in the team's existing system.
- `DOC-07` Before adding or retaining a document, ask: who will use this after merge, and to do what? Once its purpose is complete, retire it unless the project requires retention.

## Data engineering

- `DATA-02` In review, ask: can I follow one record from arrival to publication, see when each assumption becomes safe to rely on, and tell what happens if it fails?
- `DATA-03` Let the entry point show what arrives, which decisions affect it, and what gets published. Make inputs and controls easy to find; name intermediate values where they are produced.
- `DATA-04` Prefer composition to inheritance. Pass data and results explicitly between steps rather than relying on shared mutable state or the order of earlier method calls. Keep small helpers local while they make the flow easier to follow; extract them when they obscure it.
- `DATA-05` Distinguish what arrived from what the pipeline accepts. Where practical, enforce each guarantee with a type or constraint at the boundary where it becomes true. Downstream steps can rely on it unless a later operation can invalidate it.
- `DATA-06` Make the effect of rejection explicit. If consumers expect a complete delivery, stop publication rather than silently publishing the remainder. If partial delivery is supported, make that outcome visible to consumers.
- `DATA-01` Design retries so replaying a delivery neither loses changes nor applies them twice. Recover from what actually committed, not from job status alone: if publication succeeded, preserve it and resume unfinished work.
- `DATA-07` Skip a transfer only when the source is known complete through a watermark and the destination has committed every required change through it, or equivalent evidence establishes completeness. Matching maximum IDs alone can hide late arrivals; when those are possible, reconcile retained changes and apply only what is missing. Do not add a completion flag when existing evidence suffices.
- `DATA-08` In retry reviews, ask: what makes this retry safe, and what evidence makes it safe to do nothing?

## Repository layout and test lifecycle

- `LAYOUT-01` Use this placement guide at each asset bundle root or standalone project root. It is not a scaffold: do not create empty folders. Leave deployment manifests, resource declarations and tool configuration in their required locations.

```text
<bundle or standalone repo>/
├── src/                     Implementation, including runtime gates
├── tests/                   One home for retained offline and Databricks tests
└── docs/                    Only when there is material to keep
    ├── wayfinder/<feature>/  Temporary feature discovery documents
    └── domain_modelling/    Reusable domain knowledge, if no maintained home exists
```

See [Wayfinder](skills/wayfinder/SKILL.md) for discovery scope and closeout, and [Domain Modeling](skills/domain-modeling/SKILL.md) for durable definitions and decisions.

- `LAYOUT-02` Classify checks by what happens when they fail. A check that decides whether live processing or publication may proceed is a runtime gate; keep it in `src/` with the stage it protects. A retained check that verifies behavior or output without controlling that run is a test; keep it in `tests/`, even when it runs against Databricks.
- `TEST-01` Before keeping a test, ask: after this feature is accepted, when would we run this check again, and what decision would its result change? Keep the smallest check that supplies the evidence. Retire one-off development or cutover checks once their decision is settled, and remove redundant checks when another supplies the same evidence.

## Edit at source

These instructions and the personal skills are installed from the agent-standards source checkout. Edit that source and run its PowerShell installer; do not edit installed copies. Machine-local rules are appended from a separately maintained, non-versioned overlay.
