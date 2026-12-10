## Work routing

### Select and dispatch

- Once ordinary delegation is chosen, dispatch without repeat approval. One implementation worker owns the patch, its tests, and any fixes. Other workers may handle independent research, exploration, or review in parallel; they do not edit the patch.
- Give each worker the smallest brief that preserves the user's intent, constraints, and acceptance checks. Ask it to return the outcome, evidence with retrievable references, and unresolved risks, not an activity log. At phase boundaries, preserve decisions and their reasons; retrieve raw output only when it could change the next decision.

### Review and accept

- The lead checks the decisive diff and relevant test evidence without replaying the work. Independent review never replaces that final check.
- Allow at most one follow-up repair pass by the same implementer for a concrete in-scope review finding. If there is disagreement, ambiguity, or failure, stop the loop and return to the lead. The lead accepts based on evidence. Review does not replace the user's explicit approval for destructive or external side effects.
