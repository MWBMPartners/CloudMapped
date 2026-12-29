# 3. Protect main and release-candidate, leave alpha and beta writable

- **Status:** Accepted
- **Date:** 2026-09-04
- **Decision ID:** D-002
- **Brief:** §194, §195, §196, §197, §201, §202

## Context

§194 fixes the promotion chain `alpha → beta → release-candidate → main` and
calls those branches core "strictly". It names no mechanism for enforcing that
word. §195 permits exactly one working branch, §196 forbids a PR per task, and
§197 makes `commit → push → monitor CI → inspect → fix → repush` a loop that
runs after *every* logical task. Together those sections describe a workflow with
a great deal of ordinary direct pushing and exactly four moments — three
promotions and the final merge — where a mistake is expensive and, on `main`,
publicly visible.

Nothing already in place enforces the chain reliably.

- **The client-side guard is explicitly not a guarantee.** The dev-team plugin
  ships a PreToolUse Bash guard whose verified scope is three things: a
  `git push` resolving to main or master, a force-push touching main or master,
  and any Bash command containing a live secret prefix. The plugin's own
  documentation describes it as *"best-effort string matching — NEVER the safety
  guarantee"*, and states that the authoritative protection for `main` is
  server-side GitHub branch protection. That is the tool's assessment of itself,
  not this project's scepticism about it.
- **It is scoped by posture.** At `guard: auto` the guard engages only while a
  run is active (`.dev-team/autopilot.json` present), which leaves `main`
  unguarded in an ordinary session. CloudMapped's committed
  `.dev-team/config.yml` therefore forces `features.guard: on` so that every Bash
  command is checked, run or no run. That is defence in depth. It is not the
  control.
- **The guard has never heard of `release-candidate`.** It matches main and
  master only. The branch immediately upstream of `main` — the one holding a
  build that is one promotion from release — currently has no protection at all,
  client-side or server-side.
- **The remaining safeguards are also client-side.** `origin/HEAD` points at
  `main`, so the plugin's `auto` branch resolution would branch from and target
  `main` directly; `.dev-team/config.yml` pins `git.default-branch: alpha` to
  stop that. Every one of these layers lives in a tracked file on a developer's
  machine and stops working the moment someone edits it, disables the plugin, or
  runs `git` outside the harness.

This matters more here than it would on a repository with a stable human team.
CloudMapped is executed largely by AI agents across sessions that share no
memory; a session that never reads `.dev-team/config.yml` has no idea the chain
exists. A control that depends on the pusher's cooperation is not a control at
all under those conditions. Server-side protection is the only layer that holds
when the client-side layers are absent, stale or switched off.

**Why not protect all four branches.** Requiring a pull request on `alpha` and
`beta` would put a PR in front of every iteration of the §197 loop, which during
Foundation runs many times a day. §196 explicitly forbids exactly that pattern,
and it buys no safety: `alpha` is the integration branch that `working/*` is
*supposed* to flow into (§196), so a push to `alpha` is the intended outcome of
the loop, not an accident to be caught. The throttle would be substantial and the
protection would guard the wrong door.

**Why this was an owner decision rather than an agent one.** §201 lets agents
autonomously fix CI, and §202 lists what needs approval — repository governance
appears in neither. It was escalated deliberately: a control that also binds the
owner should not be granted by the thing it is meant to restrain, and the
plugin's `gates: hybrid` posture hard-pauses on external-touching changes in any
case.

## Decision

Apply server-side GitHub branch protection to `main` and to
`release-candidate`, with identical settings:

| Setting | Value | Reasoning |
| --- | --- | --- |
| Pull request required before merging | yes, with **0 required approving reviews** | The PR is the brake and the audit trail. Approvals are not required because `CODEOWNERS` exists in zero surveyed sibling repositories and CloudMapped currently has one admin — GitHub forbids approving one's own PR, so a required approval would be a permanent deadlock rather than a review. |
| Force pushes | blocked | A force-push to `main` or `release-candidate` destroys history that other clones and any published release refer to. |
| Branch deletion | blocked | Both branches are permanent under §194. |
| Conversation resolution required | yes | A review thread — including a finding transcribed from the §249 Codex review onto the promotion PR — cannot be merged past in silence, which is what §251 demands of findings. |
| `enforce_admins` | **false** | Deliberate. See Consequences. |
| Required status checks | **none configured yet** | See Consequences and Open questions. |
| Push restrictions (user/team allowlist) | none | With a single admin it adds administration and no protection. |

`alpha` and `beta` are left writable, deliberately and on the record, so the
§197 loop keeps running at full speed on the branches where fast iteration is
the point.

**Departure from the brief's literal text.** The brief never mentions branch
protection; it states the chain and expects it to be honoured. This ADR adds a
mechanism the brief does not specify, and adds pull requests at **two** of the
three promotion boundaries — `beta → release-candidate` and
`release-candidate → main`, the two branches being protected. Promotion from
`alpha` into `beta` needs no pull request, because `beta` is deliberately left
writable; an earlier count of three gated boundaries here was wrong and is
corrected. Even two sits close to §196's prohibition. §196 forbids a PR
*per task* and stacked PRs; a PR at a promotion is neither. The intent — one
working branch, coherent commits, no PR sprawl — is preserved intact.

## Consequences

- Promotions to `release-candidate` and `main` now cost a pull request each,
  where before they were a `git merge` and a push. That is friction the brief did
  not ask for, accepted at two points in the lifecycle rather than at every task.
  Promotion from `alpha` into `beta` is untouched and stays a merge and a push.
- **Required status checks are not configured, so the PR gate is currently
  procedural rather than evidential.** No CI exists on this repository yet and no
  job names are stable, so there is nothing to require. Until checks are added, a
  PR can be merged to `main` with nothing having been run. This is a real hole,
  recorded here rather than papered over.
- **When checks are added, the names are a trap.** Branch protection and
  repository rulesets are *additive* — configuring one does not replace the
  other, and the union of both applies — and a required check context must match
  the name the check run **actually emits**. That is not reliably the literal
  `name:` in the workflow YAML: names can be expression-expanded at runtime, and
  a reusable workflow reports under a caller/callee compound name rather than the
  callee's own. An earlier draft of this ADR claimed a byte-for-byte match
  against the job's `name:` field; that is corrected here, because acting on it
  produces a required context that nothing ever reports and a PR that waits
  forever for it. The way to get it right is to run the workflow once, inspect a
  real check run, and copy the name it emitted — and to require a single stable
  aggregate gate job that fans in on the rest, rather than pinning many
  individual check names that each move when a job is renamed or a matrix
  changes. The estate survey flagged this specifically. Any required check must
  therefore be added in the same change as the workflow that produces it, and
  both mechanisms audited together rather than one assumed to be the only one in
  force.
- **`enforce_admins` is false by choice, and it weakens the control.** It leaves
  the owner an emergency path when CI is wedged or a release must go out, but it
  also means the protection is a speed bump for exactly the account most able to
  do damage. The deterrent is the audit trail, not the mechanism. The trade-off
  degrades if the repository ever gains a second admin, at which point it should
  be revisited rather than inherited.
- **`alpha` and `beta` can still be force-pushed or deleted.** An agent or a
  mistyped command can lose integration work on either, and the only recovery is
  a reflog on whichever clone still has the objects. This is the accepted price
  of not throttling the §197 loop, not an oversight.
- **The configuration is invisible in the repository.** Branch protection is
  server-side state: it does not appear in a diff, cannot be reviewed in a PR,
  and can be changed silently by anyone with admin rights. The settings table
  above is the record of intent; the live settings must be re-read against it
  rather than assumed, and this ADR updated if they are ever changed.
- **Two overlapping controls can drift.** The client-side guard and the
  server-side protection now disagree about scope by design — the guard covers
  main and master, the protection covers main and release-candidate. Neither is
  the other's mirror, and nobody should read one as evidence about the other.
- Dependabot raises security PRs only against the default branch, which is
  `main`, and `target-branch` does not change that — reaching the channel
  branches needs a separate backport mechanism, which the house practice of a
  security-backport workflow onto `alpha`, `beta` and `release-candidate`
  supplies. Each such PR now arrives on a protected branch, so it must be a pull
  request with its conversations resolved before it can merge. That does not make
  unattended merging impossible: with auto-merge enabled, a PR carrying no
  unresolved threads merges on its own once its applicable requirements are met.
  Whether a security update lands without a human therefore depends on repository
  configuration and on which requirements are left unmet — an unresolved review
  thread holds it open until someone resolves it. An earlier reading of this as
  "automatic merging will not work" was too strong and is corrected.
- The PR requirement is not a review process and must not be mistaken for one.
  §249's cross-LLM review — Codex reviewing real diffs, not summaries — remains
  the review. Protection only ensures there is something to review against.

## Open questions

- **Which required status checks, and under what exact names.** Deferred until CI
  exists and job names have settled; adding them is a follow-up change, not a
  revision of this decision. At least one of the eventual workflows — signing and
  notarisation — cannot be written in final form while **OG-7 (Apple Developer
  Team ID)** is open, since no real signing job can run without it. OG-7 is not
  closed here and nothing in this ADR depends on it being closed.
- **Whether `main` and `release-candidate` should later diverge** in strictness —
  for example a linear-history requirement or signed commits on `main` alone.
  Not decided; there is no evidence yet about how promotions actually behave in
  practice.
- **Revisit trigger**, per the D-002 row in `PROJECT.md`: when Foundation
  completes and the promotion cadence settles.
