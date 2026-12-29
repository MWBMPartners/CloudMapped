# Support

This document governs where to take a CloudMapped question or problem. The honest position first: **CloudMapped is pre-release, there is no shipping product, and there is no public support channel.** Nothing has been released to any user, so there is nobody to support yet and no support commitment is being made. This file exists because §183 requires it and because it is better to state the position plainly than to publish a support promise that nothing has been built to honour.

---

## Where to go

| You have | Go here |
| --- | --- |
| **A security vulnerability** | [`SECURITY.md`](SECURITY.md). Report it privately through GitHub **Security → Report a vulnerability**. **Do not open a public issue.** |
| **A bug, a defect or a gap in the plan** | A GitHub Issue on this repository. GitHub Issues are part of this project's state (§182), so an issue is the right home for anything that needs tracking. |
| **A question about how CloudMapped is meant to work** | [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) for the design, [`PROJECT.md`](PROJECT.md) for what has actually been decided and what is still open. |
| **A question about how to work on it** | [`CONTRIBUTING.md`](CONTRIBUTING.md). |
| **Something not working once there is something to run** | [`docs/TROUBLESHOOTING.md`](docs/TROUBLESHOOTING.md) (§188). |
| **A decision that is blocked** | Check the open gates OG-1 to OG-9 in [`PROJECT.md`](PROJECT.md) first. If it is one of those, it needs the owner, not a support request. |

Routing is **internal only**. This repository is private and proprietary (D-001) and there is no external support address, help desk, forum or community channel for CloudMapped. If one is stood up before release, it will be named here.

---

## Diagnostics

Once CloudMapped runs, it will produce a **one-click diagnostics package** (§162) so that a problem report carries the facts without a back-and-forth. The package is specified to include:

| Field | |
| --- | --- |
| Application and runtime version | The four version axes are independent (§13–§15) — the product version alone is not enough. |
| Build and commit SHA | |
| Update channel | Alpha, Beta, Release Candidate or Stable (§120). |
| Operating system and architecture | |
| Providers | Which are configured and what health state each reports (§149). |
| Helpers | Which executors and bundled binaries are present, and their versions. |
| Service status | Whether the Background Transfer Service is present, running and protocol-compatible. |
| Recent errors, **redacted** | Structured logging redacts sensitive data at the point of emission, not at the point of export (§161). |

A diagnostics package must never contain a credential, a token, a key or the contents of a user's files. If one ever does, that is a security report, not a support ticket — see [`SECURITY.md`](SECURITY.md).

§163 additionally allows time-limited, provider-specific or job-specific verbose logging for support purposes, which **expires automatically** rather than being left switched on.

None of this exists yet. It is specified, not built.

---

## What CloudMapped will not promise

Support statements must not overreach into things CloudMapped does not control (§228). CloudMapped will not imply:

- permanent storage where the provider does not guarantee it;
- guaranteed uptime for a third-party provider;
- any endorsement of a provider.

**The provider's own terms remain controlling.** A problem with a provider's service, pricing, retention or availability is a matter for that provider, and CloudMapped's support position cannot substitute for their terms.

Likewise, where a transfer is running inside a host application with no persistent agent available, the interface must state plainly that quitting the application stops the operation (§19). Support does not paper over a capability the build does not have.

---

## Open questions

| # | Question | Gate |
| --- | --- | --- |
| 1 | **What is the support channel at release?** No help desk, email address, forum or community space exists for CloudMapped, and this document does not invent one. Needs an owner decision before the first build reaches anyone outside the team. | — |
| 2 | **What response-time expectation, if any, is published?** Deliberately blank rather than filled with a commitment nothing has been built to honour. Interacts with the plan tiers, which are themselves undecided. | **OG-9** |
| 3 | **Which channels receive support once releases begin?** Related to the supported-versions table in [`SECURITY.md`](SECURITY.md), which is also empty for the same reason. | — |
| 4 | **Where does a diagnostics package go?** Attached to an issue by the user, or uploaded to an MWBM endpoint? The second option is a privacy and data-handling decision that has not been taken, and it would need a defined retention position. | — |
