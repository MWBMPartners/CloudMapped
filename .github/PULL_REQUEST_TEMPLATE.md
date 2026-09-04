<!--
CloudMapped pull request.

§196 says: no PR per task. Use coherent commits on the one working branch and
open a PR when a body of work is ready to promote. Work flows working/* -> alpha,
then alpha -> beta -> release-candidate -> main (§194). Never merge to main
without asking.
-->

## What this changes

<!-- What actually changed and why. Cite brief sections as §N. -->

## Evidence

<!--
Paste REAL command output, not claims. A report with no pasted evidence is
treated as unverified, and a hollow or tautological passing test does not
satisfy a "tests pass" criterion.
-->

## Checklist (§197, §253)

- [ ] Tests written and passing — output pasted above
- [ ] Static analysis and security checks pass
- [ ] Data-safety semantics considered (§254) — or N/A
- [ ] Credential and key handling reviewed (§255) — or N/A
- [ ] Accessibility satisfied for any UI change (§135) — or N/A
- [ ] Documentation and any affected ADR updated in this same change
- [ ] Issue, Project and Milestone state matches reality
- [ ] Independent review done by someone/something that did not build it (§249)
- [ ] No open decision gate (OG-1…OG-9) was silently resolved

## Owner approval

<!-- §202 requires approval BEFORE: major product feature, major UX redesign,
     pricing, tier design, paid/free gating, breaking APIs, destructive DB
     migrations, major provider roadmap change, incompatible architecture. -->

- [ ] Not required
- [ ] Required and obtained — link:
