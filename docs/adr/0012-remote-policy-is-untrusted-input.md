# 12. Remote policy is untrusted input and can never issue commands

- **Status:** Accepted
- **Date:** 2026-09-04
- **Brief:** §38, §121, §145, §146, §147, §148, §149

## Context

§145 nominates MWBM-intAppsAPI as CloudMapped's remote policy and control plane
and lists ten uses for it. §146 keeps policy and licence apart: policy answers
*is this operationally available*, licence answers *does this user possess the
entitlement*. §147 draws the hard line — remote policy must never be able to
issue arbitrary commands: no deleting local user data, no extracting passwords,
no exporting encryption keys, no running shell commands. §148 requires that
validated policy is cached so an MWBM infrastructure outage does not randomly
break safe existing operations. `RemotePolicy` is one of the four terms in
§36's intersection, alongside `ProviderCapability`, `PlatformCapability` and
`UserEntitlement`.

**§147 as written is a promise, and a promise is the weakest form of a security
property.** It holds only for as long as every future change to the policy
client is reviewed by someone who remembers it. The forces below argue that it
has to be made structural instead — a property of the parser and the type
system, so that the forbidden behaviours have no field to arrive in.

**The verified state of the backend changes the threat model.** From the
grounding survey:

- **Of §145's ten listed uses, `main` supports two.** Feature flags are a bare
  `is_enabled` boolean with an `enabled_at`/`disabled_at` schedule and an
  unschema'd `metadata_json`; release channels are a free-form `channel_name`
  with `update_url` and `current_version`. Provider enable/disable,
  compatibility, an emergency kill switch beyond that one bit, minimum version,
  staged rollout, provider degradation, entitlement requirement metadata and
  runtime compatibility have **no schema, no endpoint and no storage**.
- **§148's "cache validated policy" is not currently satisfiable.**
  `web/src/Core/Response.php` emits `Cache-Control: no-store, no-cache,
  must-revalidate` on every response, with no ETag, no `Last-Modified` and no
  304 path. `hash_hmac` appears at four sites and none of them signs an
  app-facing response. There is nothing to validate.
- **The capabilities §148 needs exist only on one unmerged branch.** Response
  signing, ETag/304 conditional polling and staged rollout live on
  `origin/feat/feature-targeting-consolidated` — 64 commits ahead, 120 files,
  no open PR — which also moves production to a new hostname with no alias from
  the old one.
- **Even on that branch, signing is symmetric HMAC** keyed with a per-app secret
  that ships inside the binary and is extractable. MeedyaDL's own source
  documents that key as *"attribution and abuse filtering, not a security
  boundary."* It authenticates the channel, **not the policy author**. §148 as
  written implies an asymmetric signature over a versioned policy envelope,
  which does not exist and is not planned. This is **open gate OG-2** and this
  ADR does not close it.
- **§149's nine provider-health states cannot be carried.** A flag is one bit;
  even on the branch the richest available answer is one boolean plus a short
  notice string. Healthy, Degraded, Rate Limited, Authentication Required,
  Maintenance, API Incompatible, Disabled Remotely, Deprecated and Retired do
  not fit through that.
- **§38's tier-3 compatibility override has no numeric field to live in.** No
  maximum file size, chunk size, concurrency, rate or timeout exists on the
  app-facing surface. The only vehicle is `metadata_json`, an unschema'd,
  admin-authored blob. That is **open gate OG-3**, and it carries a sharp point:
  the moment CloudMapped interprets that blob as instructions, it has become
  exactly the command channel §147 forbids.
- **Rate limiting keys on client IP, not on app**, at 60 requests per minute for
  the whole app group, with two database round-trips per request on shared
  hosting and no 304 on `main`.
- **Baking `api.mwbmpartners.ltd` into a build bakes in a host the branch
  replaces.**

Three of those findings compound. The transport authenticates the channel and
not the author; the payload most likely to be offered is untyped; and the server
will not reject a malformed policy before sending it to us. Whatever trust
design CloudMapped adopts has to hold with none of that fixed, because none of
it is CloudMapped's to fix.

## Decision

**The policy client treats every response as untrusted input** — the same
posture it would take toward a file downloaded from a stranger. Four rules make
§147 structural rather than aspirational. What follows is the design a policy
client will be built to *if* one is built: whether CloudMapped consumes a live
policy feed at all is **OG-2**, and none of this exists in code today.

1. **Parse into a closed, strongly-typed schema that the client owns.** Every
   field is a declared type with a declared domain. Unknown fields are
   **ignored, not interpreted** — not stored for later interpretation, not
   logged into anything that feeds behaviour, not forwarded to a consumer.
   Unknown enumeration cases decode as `unknown` and resolve as unknown; they
   never decode as a new behaviour.
2. **Enforce hard client-side bounds, and treat a breach as invalidating.** Every
   numeric that policy may influence is checked against a compiled floor and
   ceiling before it reaches `ProviderPolicy`. A value outside that range is
   **not clamped into range and applied** — it invalidates the entire snapshot,
   which is then discarded under rule 3, and the rejection is recorded as a
   policy anomaly. (An earlier formulation of this rule clamped the offending
   value and carried on, which contradicted rule 3; whole-snapshot rejection is
   the single treatment that applies.) A policy asking for four-gibibyte chunks
   or four thousand concurrent connections is not a document with one bad field
   in it — it is a document whose integrity is in doubt, and applying the rest of
   it would put CloudMapped in a configuration nobody authored, designed or
   tested: half a policy the operator did not write and half a fallback the
   project did not choose. Rejecting the whole snapshot is the only treatment
   that keeps the resulting state one somebody has actually reasoned about.
3. **Fail closed to last-known-good, then to compiled defaults.** Any snapshot
   that is malformed, unparsable, unreachable, or invalidated by rule 2 is
   discarded whole — no field of it is applied — and the effective policy
   resolves to the cached last-known-good snapshot (§148); with no cache, to the
   compiled conservative defaults, which are §38's tier 4. Never to an unbounded
   allow, and never to a hard stop that a network outage can trigger.
4. **Policy can only narrow.** `RemotePolicy` contributes a deny or an unknown
   to §36's intersection and has **no vocabulary for allow**: there is no field
   whose presence turns on anything that `ProviderCapability ∩
   PlatformCapability ∩ UserEntitlement` did not already permit. It may narrow a
   capability, tighten a limit within schema and bounds, and carry a notice
   string that is displayed as inert text and never parsed. A fully hostile
   policy service can therefore degrade CloudMapped toward its compiled defaults
   and stop work; it cannot start any.

What makes this structural rather than a promise: **no field in the schema names
a filesystem path, a credential, a key identifier, a command, or a URL the
client will act on by itself.** The forbidden operations in §147 have nowhere to
arrive. Notice strings render as text with no markup interpretation and no
automatically followed link, because the notice is the one attacker-controlled
string that reaches a user's eyes.

Polling is infrequent and jittered, and the cached snapshot answers every
question in between; nothing on the transfer hot path performs a policy fetch. A
`TransferJob` may sit in `waitingForPolicy` only for a locally-decided reason,
never pending a network round-trip. The policy endpoint is runtime
configuration with a compiled default, **not a constant compiled into a signed
binary** — whichever hostname survives OG-2, a build must not be the thing that
pins it.

**Where this departs from the brief's literal text.** The brief is authoritative
about intent, and several of its factual premises here were contradicted by the
survey.

- **§145 calls intAppsAPI a control plane; CloudMapped does not treat it as
  one.** Policy is a constraint feed. Nothing in CloudMapped is *controlled* by
  it; things are only *forbidden* by it. The intent — central operational
  override — is honoured within the narrow-only rule.
- **§148 says "cache validated remote policy". The design proposed here caches
  last-known-good policy and does not claim it is validated**, because no
  signature covers any app-facing response today and the branch's signature
  authenticates the channel, not the author. Nothing here is implemented:
  **there is no product code in this repository at all** — an earlier draft of
  this ADR said the caching half was "implemented now", which was simply untrue.
  Both halves are proposed and both wait on **OG-2**, which asks whether an
  unsigned snapshot is an acceptable thing to cache and indeed whether remote
  policy ships in version 1 at all. This ADR neither answers that nor
  pre-empts it.
- **§121's chain — intAppsAPI → Update Policy → Update Manager → transport — is
  not built as drawn.** The Update Policy object does not exist, the endpoint's
  only computation is a SemVer comparison, and nothing signs `update_url`, which
  makes the update descriptor unauthenticated policy. Update trust therefore
  stays with the updater's own release signing (**OG-1**), and policy
  contributes at most a channel name matched against a closed compiled set.
- **§38's tier 3 is left absent, not improvised.** Until **OG-3** is answered,
  the client parses no tier-3 override at all and limit precedence runs 1, 2, 4.
  That is a documented hole in §38's ladder, chosen deliberately over writing a
  `metadata_json` interpreter on this project's own authority — which is the
  vector §147 forbids.
- **§149's nine health states are not sourced from policy.** Health is derived
  locally from observed provider behaviour and the §39 limiter's circuit-breaker
  state, with `RemotePolicy` able to contribute only the one state it can
  actually express: disabled remotely.

## Consequences

- **CloudMapped must function correctly with no policy service reachable at
  all** (§148). This is a permanent test obligation, not a one-off: every
  capability path needs a case with the policy client returning nothing, and the
  compiled default set becomes a maintained artefact that must be reviewed
  whenever a capability or a limit is added. Neglect it and the fallback drifts
  from *safe* to *wrong* without anyone noticing, because the fallback path is
  the one nobody exercises day to day.
- **The client owns and enforces the whole schema, with no server-side
  validation.** Malformed policy is caught only in the client, so an operator
  authoring something the fleet will ignore receives no rejection — the console
  and the fleet can silently disagree, and the anomaly log is the only place
  that surfaces. Worse, schema evolution becomes a client-release problem: a new
  policy field is inert until a build that knows it has shipped, so the policy
  plane is only ever as current as the *oldest installed version*. That is the
  opposite of what an emergency control plane is for. Whole-snapshot rejection
  sharpens this: one out-of-range number in an otherwise good document costs the
  fleet the whole document, and those installations quietly hold their previous
  policy while the console shows the new one. That brittleness is accepted as
  the price of never running a configuration nobody designed.
- **The kill switch is weaker than §145 implies, deliberately.** Narrow-only
  means policy can stop a provider; it cannot repair one, cannot roll a client
  back, cannot instruct a purge or a forced re-authentication. §147 forbids
  precisely that power, so the cost is accepted with open eyes: some incidents
  will require an application release rather than a flag, and the release path
  is days where a flag would have been minutes.
- **Rate limiting keys on client IP rather than on app, at 60 requests per
  minute.** Many CloudMapped installations behind one NAT — an office, a campus,
  a VPN egress — share a single bucket, and the busiest such site is throttled
  first. That argues for infrequent polling and aggressive caching, which in
  turn makes **policy propagation slow by design**: a change made in the console
  reaches the fleet in hours, not seconds. With no 304 on `main`, every poll is
  also a full response and two database round-trips on shared hosting.
- **Last-known-good is sticky and can be stale indefinitely.** A machine offline
  for months applies a months-old policy. The cache carries no expiry, because
  expiring it into a deny would hand a network outage exactly the power §148
  forbids — so a stale allow can outlive the decision that revoked it, and this
  design offers no way to guarantee otherwise.
- **Anyone holding the extractable per-app key can serve policy.** Because
  policy can only narrow, the worst outcome is denial of service plus a
  misleading notice string — bounded, but real, and a user can still be socially
  engineered by text that appears to come from MWBM. This bounds the damage from
  **OG-2**; it does not resolve it.
- **Two of the four capability layers would behave differently under failure.**
  `UserEntitlement` is designed to cache a signed snapshot (§144); `RemotePolicy`
  would cache an unsigned one. Anyone reading the intersection has to be told
  why, every time. Whether that asymmetry is acceptable is precisely what
  **OG-2** asks, so it is stated as a cost of the proposed design rather than as
  a settled property.
- **Locally-derived provider health will disagree with what an operator believes
  they published**, for as long as OG-2 stands and §149's states have no wire
  representation. Support conversations will have to reconcile the two.
- **§38's precedence ladder ships with a missing rung.** Any provider
  incompatibility that a remote numeric override would have fixed instead
  requires a client release until OG-3 is answered.

## Open questions

- **OG-2 — intAppsAPI sequencing and the meaning of "validated".** Does
  CloudMapped block on `origin/feat/feature-targeting-consolidated` merging plus
  DNS and TLS for the new hostname, design to the branch contract and treat
  `main` as pre-release, or ship version 1 with no remote policy at all? And is
  §148's "validated" satisfied by symmetric HMAC with an extractable key, or
  does it require the asymmetric signature over a versioned envelope that nobody
  has planned? This ADR fixes how policy is *treated* once it arrives. It does
  not decide whether policy arrives at all, and it does not close the gate.
  Until OG-2 is settled by the owner, any executable scaffolding written for
  this area runs against compiled-in defaults or local test fixtures — never
  against a live policy feed — so that no build acquires a dependency on an
  answer the project has not been given.
- **OG-3 — the §38 tier-3 override schema.** If limits ride in `metadata_json`,
  CloudMapped invents and enforces the entire schema client-side with no
  server-side rejection. Who defines it, and is that acceptable given that
  interpreting the blob is the vector §147 forbids? Until answered, tier 3 is
  absent rather than guessed.
- **OG-1 — the Sparkle appcast URL.** §121 routes update policy through
  intAppsAPI, and nothing signs `update_url` there. Which URL the updater trusts,
  and how a release is signed, is decided in the updater work, not here.
- **How is a policy anomaly surfaced, and to whom?** Rejected snapshots and ignored
  fields are recorded, but whether they reach a diagnostics bundle, telemetry or
  only a local log is undesigned. §83 requires CloudMapped to answer *why did
  this happen*, which suggests a user-visible reason string at minimum. Not
  settled.
- **Does any consuming application need to observe `RemotePolicy` directly, or
  only `EffectiveCapability`?** §15 has a consumer shape its interface from a
  queried capability set, and §27 has consumers ask for outcomes rather than
  mechanisms — both argue for the latter. The integration protocol has not been
  written, and the question is not decided here.
