# Licensing and entitlement model

How CloudMapped decides **what a given user or application is allowed to do**.

> This is not the same document as the repository-root
> [`LICENSING.md`](../LICENSING.md), which states the legal licence of the source
> code itself. This one describes the runtime entitlement architecture required
> by §139–§144. The two are unrelated concerns that unfortunately share a word.

**Nothing here sets a price, a plan name or a billing provider.** §140 forbids
hard-coding prices and §258 lists the commercial decisions as explicitly
undecided. Those are open gates **OG-9** (pricing, plans, billing provider) and
**OG-8** (the Runtime/SDK licence). This document describes the machinery that
will carry whatever answer arrives, and is deliberately designed so that answer
can change without rearchitecting.

---

## 1. Four separate identities (§139)

The most common way an application of this shape goes wrong is conflating these.
They are distinct, and the data model keeps them distinct:

```text
CloudMapped Account
        ↓ grants
   Entitlements
        ↓ apply to
     Devices
        ↓ hold
Provider Connections
```

| Concept | What it is | What it is **not** |
|---|---|---|
| **CloudMapped Account** | The identity that owns entitlements. | A provider account. |
| **Entitlement** | A capability the account has been granted. | A feature flag (see §3 below). |
| **Device** | A registered installation (§92: installation UUID, name, OS, optional keypair, revocation, registration state). | A user. |
| **Provider Connection** | Credentials and settings for one remote account (§42). | A CloudMapped account. |

§139 states the rule plainly: **provider accounts are not CloudMapped accounts.**
A user may hold five Bunkr accounts and no CloudMapped account, or the reverse.
§42 requires multiple accounts per provider from day one — there is never a
singleton `bunkrAccount`.

---

## 2. Granular entitlements (§141)

Entitlements are fine-grained capability keys, not plan tiers. Plans are simply
*bundles* of entitlement keys, which is what lets commercial policy change
without touching enforcement code.

Illustrative keys from §141 — the shape, not a committed list:

```text
provider.bunkr
provider.s3
feature.multipleAccounts
feature.multipleProviders
feature.advancedTransfers
feature.deviceSync
feature.encryption
feature.businessSecurity
```

Enforcement points check a key. They never check a plan name, and they never
check a price. If a key later moves between plans, no enforcement code changes.

---

## 3. Entitlement is not policy (§146)

These answer different questions and must never be merged:

| | Question | Source | Failure mode if merged |
|---|---|---|---|
| **Remote policy** | *Is this operationally available at all?* | MWBM-intAppsAPI (§145) | A billing outage disables a provider for everyone |
| **Entitlement** | *Does this user or application possess the right?* | Licensing service (§143) | A provider outage looks like a licensing failure |

Both feed the §36 capability intersection, alongside what the provider and the
platform can actually do:

```text
ProviderCapability ∩ PlatformCapability ∩ UserEntitlement ∩ RemotePolicy
                          = EffectiveCapability
```

A capability is available only if **all four** permit it. The UI reports which
one denied it, because §83 requires CloudMapped to answer "why did this
happen?" — "you do not have this feature" and "this provider is currently
disabled" are very different answers to a user, and conflating them generates
support load and mistrust.

See [`CAPABILITY_MODEL.md`](CAPABILITY_MODEL.md) for the intersection, and
[ADR-0012](adr/0012-remote-policy-is-untrusted-input.md) for why the policy
input is treated as untrusted.

---

## 4. First-party applications need not carry a consumer licence (§142)

This follows directly from §6, which is a hard product rule: a user installing
MeedyaConverter must **never** be told to buy or install CloudMapped for an
advertised feature of MeedyaConverter to work.

The model therefore supports four independent entitlement sources:

| Source | Meaning |
|---|---|
| **CloudMapped consumer entitlement** | The user bought CloudMapped. |
| **Host-app bundled entitlement** | The host application carries entitlement for the functionality it advertises. |
| **Business entitlement** | Seat-based, organisation-issued (§180). |
| **Internal / promotional** | Staff, testing, trials. |

A host application's bundled entitlement is **scoped to what that application
advertises**. MeedyaConverter shipping upload-to-S3 does not entitle its user to
CloudMapped Desktop's drive mounting, device sync or encryption. §22's scoped
permissions enforce this at the API surface: a client application holds scopes
such as `endpoint.use` and `transfer.submit`, never blanket access.

**The exact commercial policy is OG-9 and remains undecided.** What is decided
is that the architecture must express all four sources without special cases.

---

## 5. Billing is behind an adapter (§143)

```text
CloudMapped Licensing Service
            ↓
Billing / Entitlement Adapter
            ↓
   RevenueCat  |  future provider
```

§143 names RevenueCat as a candidate and requires it be abstracted. §258 says
the billing provider is undecided.

**Build the adapter seam regardless of which provider is chosen.** No code
outside the adapter refers to a billing vendor's types, receipts or webhooks.
The licensing service deals only in entitlement keys and validity windows.

This is not speculative generality: subscription vendors are switched more often
than most components, and a vendor's SDK reaching into feature-gating code is
extremely expensive to unpick later.

---

## 6. A licensing outage must never lock a user out of their data (§144)

This is the non-negotiable requirement in this document, and it follows from
§2's principle that licensing must never cause data loss or prevent reasonable
recovery of user-owned content.

CloudMapped caches **signed, validated entitlement snapshots** with an explicit
validity window. When the licensing service is unreachable:

1. The cached snapshot continues to apply for its validity window.
2. Beyond that window, behaviour degrades **gracefully and asymmetrically** —
   see the table below.
3. Already-authorised storage stays accessible. Existing local data stays
   readable and existing remote content stays retrievable.

| Operation | Behaviour when entitlement cannot be verified |
|---|---|
| Read local files | **Always permitted.** It is the user's data. |
| Download / retrieve existing remote content | **Always permitted.** §2 requires reasonable recovery of user-owned content. |
| Continue an in-flight transfer | Permitted to completion, including verification and commit. Interrupting mid-transfer risks the data-integrity guarantees in §254. |
| Start a new transfer using a previously entitled feature | Permitted for the cached validity window. |
| Enable a *new* paid feature | Denied until entitlement can be verified. |

The asymmetry is deliberate: **verification failures restrict new privilege, but
never revoke access to data the user already has.** A CloudMapped billing
outage, or an expired card, must not turn into a user's files becoming
unreachable.

Snapshots must be signed so a cached snapshot cannot be forged locally. Note the
open problem this shares with §148: the estate's current signing approach is
symmetric HMAC with a key that ships inside the binary, which authenticates a
channel rather than an author. An entitlement snapshot needs stronger
guarantees than that, and this is unresolved — see **OG-2**.

---

## 7. Business and organisation entitlements (§180)

Anticipated but not built. The organisation model adds users, roles, devices,
applications, endpoints, jobs, security policies, encryption policies and audit.

Two constraints already bind the data model so this remains reachable:

- Every job records its owning user, submitting application, credential scope,
  source permission and destination grant (§113). Retrofitting ownership onto
  jobs later is painful.
- Entitlements attach to an account, not a device, so seat reassignment does not
  require a device to be rebuilt.

§181 requires not blocking future MDM, Intune, silent installation, enterprise
scripting or Linux package deployment.

---

## Open questions

- **OG-9** — pricing, plan names, plan shape and billing provider. §258 lists
  these as undecided and §140 forbids hard-coding prices.
- **OG-8** — the Runtime / Integration SDK licence, deferred from D-001. It
  interacts with §142: if host applications embed the runtime, the SDK's licence
  and the bundled-entitlement model have to agree.
- **OG-2** — how an entitlement snapshot is signed such that validation is
  meaningful. Symmetric HMAC with an extractable key is not sufficient for this
  purpose, and nothing stronger currently exists.
- The exact scoping rule for a host-app bundled entitlement — how "what the
  application advertises" is expressed as a machine-checkable set of entitlement
  keys — is undesigned. It needs to be, before §239's runtime work.
