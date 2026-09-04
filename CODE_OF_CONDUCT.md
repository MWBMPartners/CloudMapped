# Code of Conduct

This document governs the standard of behaviour expected of everyone working in the CloudMapped repository — the internal MWBM team, contractors, and the AI agents that write and review code here. §183 says to *consider* a code of conduct; this is that consideration answered proportionately. CloudMapped is a private, proprietary repository with no external contributors and no public community, so this is a short professional working standard rather than a large public-community document. If CloudMapped ever opens to outside contributors, this should be replaced with the Contributor Covenant, which is what the sibling repositories that have a code of conduct already use.

---

## The standard

Work here is expected to be professional, direct and courteous. Concretely:

| Expected | Not acceptable |
| --- | --- |
| Criticise the work, precisely and with evidence. | Criticising the person. |
| Say plainly when something is wrong, including when it is your own. | Letting a known defect through to avoid an awkward conversation. |
| Ask when you do not know. | Guessing and presenting the guess as fact. |
| Accept a correction and move on. | Relitigating a settled decision without new information. |
| Treat colleagues, reviewers and reviewees with respect regardless of seniority, background or any personal characteristic. | Harassment, discrimination, personal abuse, or sustained disruption in any form. |
| Keep proprietary material inside the repository and the team. | Sharing source, credentials, customer data or unreleased plans outside MWBM Partners Ltd. |

Harassment and discrimination are not tolerated in any form, and this is not negotiable against any amount of technical contribution.

---

## Where it applies

Everywhere work on CloudMapped happens: this repository, its issues, pull requests, review comments, commit messages, ADRs and documentation; internal channels where CloudMapped is discussed; and interactions with sibling MWBM repositories and their teams on CloudMapped's behalf.

---

## Honesty about the work

This project has a specific failure mode worth naming, because the estate has already been bitten by it: **describing scaffolding as if it were working software**. A sibling repository reopened forty issues in a single day after they were closed as complete and later found to be scaffolding, and now mandates verified-only status reporting.

CloudMapped inherits that discipline as a conduct matter, not merely a process one:

- Claims of working software are backed by evidence pasted from a real run, never asserted (§253).
- A plan is never presented as a shipped fact. This documentation set is written in the future voice for exactly that reason.
- Independent review is done by someone or something that did not build the thing (§249).
- "I do not know", "this is blocked", and "nothing high-impact is left" are complete, acceptable answers.

Overstating what exists is the one form of dishonesty this project is most exposed to, and it is treated as seriously as any other.

---

## Reporting a concern

Raise it with the repository owner directly, through an established internal MWBM channel. Concerns are handled confidentially as far as is practical. There is no separate anonymous reporting route and this document does not invent one.

**Do not** raise a conduct concern as a public GitHub issue, and do not raise a security matter here — that goes to [`SECURITY.md`](SECURITY.md).

---

## Enforcement

The repository owner decides what happens, proportionately to what occurred. The available responses are a private correction, a formal warning, removal of repository access, and — for contractors or agents — ending the engagement. Confidentiality and proprietary-information breaches may additionally carry contractual consequences that sit outside this document.

---

## Open questions

| # | Question | Gate |
| --- | --- | --- |
| 1 | **Who handles a concern about the repository owner?** The only reporting route named here is the owner. A small private team makes this awkward rather than impossible, but no alternative escalation path is defined. Needs an owner decision. | — |
| 2 | **Does this become the Contributor Covenant if CloudMapped opens to outside contributors?** Two sibling repositories already use Contributor Covenant v2.1 and handle conduct consistently across the MeedyaSuite family. CloudMapped is not part of that family's public surface today, so it has not adopted it. | **OG-8** |
| 3 | **Does an equivalent standard bind AI agents contractually as well as normatively?** This document names agents in scope. Whether that is enforceable, and against whom, has not been settled. | — |
