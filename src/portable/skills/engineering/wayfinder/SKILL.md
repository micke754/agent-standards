---
name: wayfinder
description: Chart feature discovery as a tracker map of decision questions. Use to start or resume discovery across sessions, clarify dependencies, and hand questions to teammates. Not an implementation backlog.
disable-model-invocation: true
---

# Wayfinder

## Chart the feature

Use [grilling](../grilling/SKILL.md) when working through a decision with the user and [domain modeling](../domain-modeling/SKILL.md) when terminology changes the answer. These guide the conversation; they do not replace the tracker workflow below.

Agree on the destination: what must the team be able to decide or do when discovery ends? Check the repository and existing work items before asking the user for facts. Scan across the feature before drilling into one solution. Use concrete examples to expose ambiguous terms and assumptions. If the route is already clear and fits in this conversation, explain why no map is needed.

Otherwise, use a parent tracker item as the map and linked children as the discovery record, even when one person owns them all. Confirm the project, scope and authoritative tracker if unclear. Prefer the team's existing feature item. If GitHub work maps to Jira, use the team's configured hierarchy and links rather than maintaining a second set of decisions. Do not assume a Jira integration exists. A request to chart in a named tracker authorizes routine map and child updates within that scope; if access or authority is missing, present the proposed map in chat and say what has not been published.

## Keep the map usable

- Parent: state the destination and link each question by name. Show which questions are ready, blocked or resolved. Note important unknowns too vague for tickets and distinguish them from explicit exclusions.
- Child: ask a question whose answer changes what the team builds. State what decision it unblocks, what evidence would settle it, and any dependency. A precise but blocked question still merits a ticket. Link dependencies in the tracker; use existing labels or issue types for research, design decisions or experiments where useful.
- On resumption, read the parent and relevant children before filing anything. Work on an unblocked question the user selects or one that unlocks other decisions. Set the assignee to the person responsible for the next action when ownership is agreed, not automatically to the session user.
- Resolve factual questions with repo or primary-source evidence; use a concrete counterexample to test a design choice with the user. For research delegation follow the global routing rules: researchers report evidence, and the lead records the conclusion. Discovery does not implicitly authorize a code change, prototype branch or push.
- Put the decision, reason and evidence on its child. Resolve the child, update links/status on the parent, and surface newly unblocked questions. Stop when the destination is reached; at handoff identify the next open question and its owner. Do not mirror ticket bodies into a Markdown plan.

## Local documents and closeout

Put all feature-specific discovery documents in one `docs/wayfinder/<feature>/` directory, relative to the owning bundle (standalone repo: project root; cross-bundle feature: repository root). Reuse one stable feature slug. Link documents from the ticket they inform; create no directory when the tracker alone suffices.

At closeout ask whether a teammate can understand the decisions and next action without this directory. Keep documents that live work still needs. Move material with a named ongoing use to its maintained home and repair links before retirement. Propose deletion of the remaining feature directory for approval; do not delete it automatically or affect sibling features.

Workflow inspired by [Matt Pocock's Wayfinder](https://github.com/mattpocock/skills/tree/main/skills/engineering/wayfinder).
