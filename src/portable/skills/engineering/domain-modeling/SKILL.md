---
name: domain-modeling
description: Clarify contested domain terms and guarantees using concrete cases, existing project language and implementation evidence. Use when different interpretations would change a design.
---

# Domain modeling

Consult the vocabulary for the relevant part of the project. If the same word means different things, offer concrete alternatives and an example where the distinction changes the outcome. For example, a watermark meaning “largest ID seen” and one meaning “all changes through this ID are present” imply different retry decisions. Check claims about existing behavior against the code; surface disagreements instead of assuming the code or the proposed model is correct.

When a term settles, state its meaning and scope in the discussion. Do not create or edit a glossary, ADR or global instruction unless the user asks. Keep glossary entries about domain meaning rather than implementation. Suggest an ADR only for a consequential, hard-to-reverse trade-off whose rationale would otherwise surprise a future maintainer.

## Recording accepted domain knowledge

When asked to record reusable knowledge, use the project's maintained glossary or ADR collection for that kind of material. If there is no such home, use these paths relative to the owning bundle or standalone project root:

- Agreed definitions: `docs/domain_modelling/glossary.md`.
- Lasting domain decisions: one record per decision under `docs/domain_modelling/decisions/`.

Create only what the material requires; do not scaffold empty directories or split them by feature. Link the maintained material from the owning README. A Wayfinder ticket records the feature-specific outcome and links to the durable definition or decision rather than copying it. Keep that durable material outside the temporary discovery folder so retiring the feature notes does not retire shared knowledge.

Inspired by [Matt Pocock's domain-modeling skill](https://github.com/mattpocock/skills/tree/main/skills/engineering/domain-modeling).
