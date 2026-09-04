# CloudMapped
## Authoritative Project Brief, Architecture Specification, Development Roadmap and Standing Instructions for Claude Code / OpenAI Codex

---

# 1. PURPOSE AND STATUS OF THIS DOCUMENT

This document is the authoritative project brief, architectural specification, roadmap and standing development instruction set for **CloudMapped**.

It is intended to be supplied directly to:

- Claude Code;
- OpenAI Codex;
- other suitably capable coding, architecture, security, testing and review agents working on the project.

Treat this as a long-lived governing project specification rather than a one-off coding request.

This document deliberately distinguishes:

1. requirements that must exist in the initial architecture;
2. functionality required for the first macOS product;
3. near-term planned functionality;
4. longer-term functionality that must be anticipated without being prematurely implemented.

Do **not** interpret future architectural provisions as an instruction to build the entire roadmap immediately.

The project should evolve incrementally and deliberately.

Where implementation discoveries require architectural changes:

1. verify actual platform/provider behaviour;
2. inspect actual code and tests;
3. document the reasoning;
4. update repository documentation;
5. update relevant GitHub Issues;
6. update GitHub Project;
7. update GitHub Milestones;
8. update GitHub Wiki where relevant;
9. create or supersede ADRs for significant decisions;
10. update Claude/Codex context;
11. update handoff documentation;
12. never silently contradict this project plan.

---

# 2. CORE DEVELOPMENT PHILOSOPHY

The following principles are non-negotiable.

> **Own the orchestration; reuse mature plumbing.**

> **Make the simple case simple, the advanced case possible, and the dangerous case difficult.**

> **Never sacrifice user data merely to preserve the illusion of seamless synchronisation.**

> **Protect credentials and encryption keys as first-class security assets.**

> **Use native operating-system capabilities properly.**

> **Build native applications that genuinely belong on the platform on which they run.**

> **Avoid duplicating mature functionality across MWBM applications.**

> **The CloudMapped Desktop application is one consumer of CloudMapped technology; it is not the reusable storage runtime itself.**

> **No first-party MWBM application may require installation of the full CloudMapped Desktop application merely to provide CloudMapped-powered storage functionality it advertises as its own feature.**

> **Licensing must never cause user-data loss or prevent reasonable recovery of user-owned content.**

> **GIRFT — Get It Right First Time.**

GIRFT means:

- understand before implementing;
- investigate current APIs;
- use mature components where appropriate;
- design failure behaviour;
- design security;
- design tests;
- review;
- then implement.

It does not mean avoiding iteration.

---

# 3. PRODUCT IDENTITY

Product name:

**CloudMapped**

Potential positioning/tagline:

**Cloud storage as a native drive.**

CloudMapped begins as a native remote-storage application but its architecture is broader.

It should ultimately provide a reusable **storage endpoint, transfer, synchronisation and orchestration platform**.

Capabilities may include:

- cloud/provider storage exposed through native OS filesystem mechanisms;
- upload;
- download;
- copy;
- move;
- remote storage destinations;
- one-way sync;
- two-way sync;
- mirror;
- backup-style copy;
- provider-to-provider transfer;
- server-to-server transfer;
- device-to-device transfer;
- device-to-device sync;
- scheduled jobs;
- bandwidth policies;
- concurrency controls;
- provider-aware rate limiting;
- integrity verification;
- automatic recovery;
- optional client-side destination encryption;
- unattended/headless execution;
- reusable functionality for other MWBM applications.

Do not architect CloudMapped as:

- `BunkrDrive`;
- a Bunkr-specific application;
- a GUI wrapper around rclone;
- a GUI wrapper around rsync;
- a macOS-only architecture;
- an Electron/WebView shell;
- a set of provider-specific hacks.

---

# 4. CLOUDMAPPED IS BOTH A PRODUCT AND A TECHNOLOGY PLATFORM

The architecture must distinguish between:

## CloudMapped Technology Platform

The reusable technology containing:

- endpoint model;
- provider implementations;
- transfer engine;
- sync engine;
- verification;
- routing;
- scheduling;
- bandwidth policies;
- concurrency;
- provider rate limiting;
- encryption transforms;
- credential abstractions;
- external executors;
- persistent transfer jobs;
- reusable integration protocol.

## CloudMapped Desktop

The full end-user CloudMapped product containing:

- native desktop UI;
- filesystem/mounted-drive integration;
- account management;
- full sync management;
- transfer dashboard;
- advanced settings;
- File Provider/Explorer/etc.;
- device management;
- diagnostics;
- global CloudMapped configuration.

CloudMapped Desktop is therefore:

> **one first-party client of CloudMapped Runtime/Core.**

It is not the sole way CloudMapped functionality is consumed.

---

# 5. REVISED HIGH-LEVEL PRODUCT ARCHITECTURE

Conceptually:

```text
                    CloudMapped Technology Platform
                               │
          ┌────────────────────┼─────────────────────┐
          │                    │                     │
   CloudMapped Core      CloudMapped Runtime   Integration SDK
          │                    │                     │
          │                    │                     │
          ├──────────────┬─────┴───────┬─────────────┤
          │              │             │             │
 CloudMapped Desktop  MeedyaConverter  MeedyaManager  Other MWBM Apps
          │              │             │             │
          │              └──────┬──────┘             │
          │                     │                    │
          │              MeedyaSuite-core            │
          │              connector where useful     │
          │                                          │
          └──────────── Optional Shared ─────────────┘
                     CloudMapped Agent/Service
```

The reusable technology is the common foundation.

---

# 6. CRITICAL UX RULE FOR FIRST-PARTY APPLICATION INTEGRATION

A user installing:

- MeedyaConverter;
- MeedyaManager;
- another future MWBM application;

must **not** be told:

> Install CloudMapped separately before this advertised feature works.

For example, if MeedyaConverter advertises:

> Upload converted output to S3/SFTP/WebDAV/etc.

that functionality must be available from the MeedyaConverter installation itself.

The user may benefit from CloudMapped Desktop if it is installed, but CloudMapped Desktop is not a prerequisite.

---

# 7. THREE CLOUDMAPPED CONSUMPTION MODES

The architecture should support three major consumption modes.

## Mode A — Embedded/Bundled Runtime

Default for first-party MWBM applications.

The host application ships whatever CloudMapped runtime components it requires.

Example:

```text
MeedyaConverter
│
├── Converter UI
├── Converter Engine
│
└── CloudMapped Runtime
    ├── Endpoint API
    ├── Transfer Engine
    ├── Verification
    ├── S3
    ├── SFTP
    ├── WebDAV
    └── required worker engines
```

No separate CloudMapped installation required.

---

## Mode B — Shared CloudMapped Agent / Service

If a compatible shared CloudMapped background service exists, a first-party application may use it.

Example:

```text
MeedyaConverter
      │
      │ Submit durable transfer job
      ▼
CloudMapped Agent / Service
      │
      ├── S3
      ├── SFTP
      ├── WebDAV
      └── transfer continues after app exit
```

Advantages:

- background continuation;
- shared rate limiting;
- shared connection pools;
- central provider health;
- shared schedules;
- central activity;
- less duplicate worker execution.

This is an optimisation/enhancement, not a dependency.

---

## Mode C — Standalone Headless Runtime / CLI

For:

- automation;
- servers;
- scripts;
- other MWBM software;
- future NAS deployments;
- administrative use.

No desktop UI required.

---

# 8. RUNTIME RESOLUTION STRATEGY

A first-party host application should use an architecture roughly equivalent to:

```text
Need CloudMapped-powered transfer
           │
           ▼
Compatible shared service available?
        /             \
      Yes              No
       │                │
       ▼                ▼
Use shared service   Use bundled runtime
       │                │
       └───────┬────────┘
               ▼
        Same logical API
```

The host application's business logic should not care which execution mode is active.

---

# 9. SHARED RUNTIME MUST NOT BECOME A FRAGILE HARD DEPENDENCY

Avoid creating a brittle system-wide shared-library architecture.

Every host application should contain enough approved CloudMapped functionality to fulfil its advertised features independently.

The optional shared service should provide:

- efficiency;
- persistence;
- shared state;
- background execution;

not basic functionality required for the app to launch.

If the shared service is:

- missing;
- stopped;
- incompatible;
- damaged;
- too old;

the application should safely fall back to its compatible bundled runtime where possible.

---

# 10. BUNDLED RUNTIME SHOULD BE MODULAR

Host applications should not have to ship the entire CloudMapped product.

Example MeedyaConverter runtime:

```text
Required:
✓ Endpoint model
✓ Transfer engine
✓ Verification
✓ S3
✓ SFTP
✓ FTP/FTPS if exposed
✓ WebDAV
✓ rate limiting
✓ retries
✓ rclone worker where applicable

Not required:
✗ CloudMapped Desktop UI
✗ Finder File Provider
✗ CloudMapped menu bar
✗ full drive-mount UI
✗ unrelated provider modules
✗ device-sync UI
```

Use:

- modules;
- build features;
- packages;
- optional components;

where practical to minimise:

- binary size;
- attack surface;
- dependencies.

---

# 11. SHARED BACKGROUND AGENT

Where useful, multiple MWBM applications may share a compatible CloudMapped Transfer Agent.

Conceptually:

```text
MeedyaConverter ──────┐
                      │
MeedyaManager ────────┼──► CloudMapped Transfer Agent
                      │
CloudMapped Desktop ──┤
                      │
Other MWBM App ───────┘
```

The agent can provide:

- job queue;
- provider connections;
- retries;
- verification;
- scheduling;
- background continuation;
- common bandwidth policy;
- common provider limits.

---

# 12. SHARED AGENT LIFECYCLE

Do not create a shared-component installation nightmare.

The architecture must handle:

- installation;
- discovery;
- upgrades;
- compatibility;
- ownership;
- uninstall;
- application removal;
- multiple installed MWBM products.

One application must not remove the shared service if another application still relies on it.

Consider:

- installation registration;
- consumer registration;
- ownership/ref-counting;
- service self-registration;
- safe orphan detection.

Use platform-appropriate mechanisms rather than inventing unsafe global mutable directories.

---

# 13. RUNTIME VERSIONING

Separate:

```text
CloudMapped Product Version

CloudMapped Runtime Version

CloudMapped Integration Protocol Version

CloudMapped Provider Specification Version
```

Example:

```text
CloudMapped Desktop 2.4.0
Runtime 2.6.1
Integration Protocol v5
Provider Specification v3
```

These concepts should not be unnecessarily coupled.

---

# 14. PROTOCOL NEGOTIATION

Consumers should negotiate protocol versions.

Example:

```text
MeedyaConverter
supports integration protocol 3–5

Installed CloudMapped Agent
supports integration protocol 4–6

Negotiated protocol:
v5
```

Do not require every MWBM application to release simultaneously whenever CloudMapped evolves.

---

# 15. CAPABILITY NEGOTIATION

Protocol compatibility alone is not enough.

Clients should query runtime capabilities.

Examples:

```text
provider.s3.upload
provider.sftp.upload
feature.remoteChecksum
feature.backgroundContinuation
feature.serverSideCopy
feature.encryptedDestination
feature.deltaTransfer
```

The host application should enable/disable its UX based on actual runtime capability.

---

# 16. MEEDYASUITE-CORE ROLE

`MWBMPartners/MeedyaSuite-core` is already intended as shared infrastructure across the Meedya family.

It is therefore an appropriate place for a **thin CloudMapped integration connector**.

Possible working crate name:

```text
meedya-cloudmapped
```

Exact name is a decision that may evolve.

Its responsibilities should be:

- idiomatic Rust API;
- service/runtime discovery;
- integration protocol;
- job submission;
- job status;
- transfer receipts;
- endpoint selection;
- Meedya-specific workflow adapters.

It should **not** contain independent implementations of:

- S3;
- FTP;
- SFTP;
- WebDAV;
- Bunkr;
- CloudMapped routing;
- CloudMapped rate limiting;
- CloudMapped verification.

---

# 17. SWIFT BINDINGS / OTHER LANGUAGE BINDINGS

Because different MWBM applications may use different languages, the integration architecture must not require them to duplicate storage logic.

Potential consumers include:

- Rust;
- Swift;
- future Windows-native languages;
- CLI/script environments.

Possible integration surfaces:

- native package;
- stable service protocol;
- C ABI/FFI where appropriate;
- Swift Package;
- Rust crate;
- CLI JSON protocol.

Do not prematurely lock the entire architecture to a single language ABI.

---

# 18. MEEDYACONVERTER INTEGRATION EXAMPLE

MeedyaConverter may conceptually expose:

```text
After Conversion

Upload to:
[S3 Archive             ▼]

Verification:
[Strong                  ▼]

Bandwidth Profile:
[Background              ▼]

Delete local output after verified transfer:
[ ]

[Convert]
```

The user should not need to know that CloudMapped technology powers the upload.

---

# 19. DURABLE FIRST-PARTY APP HANDOFF

A host application should be able to submit a persistent transfer.

Example:

```text
MeedyaConverter
      │
      │ Conversion completes
      ▼
Submit TransferJob
      │
      ▼
Receive Job UUID
      │
      ▼
MeedyaConverter may exit
      │
      ▼
CloudMapped Agent continues
      │
      ▼
Verification
      │
      ▼
Committed
```

Where no persistent agent is available:

- host application may continue using its embedded runtime;
- UX should clearly communicate if exiting would stop the operation.

---

# 20. TRANSFER RECEIPTS

Completed jobs should produce a durable receipt.

Potential fields:

- job UUID;
- client application;
- source identity;
- source content generation;
- destination endpoint;
- destination remote ID;
- transfer size;
- selected route;
- executor;
- verification method;
- checksum where appropriate;
- start;
- completion;
- result.

This may be stored by the consuming app.

---

# 21. FIRST-PARTY APPLICATION IDENTITY

Applications accessing a shared CloudMapped service must have identities.

Potential fields:

```text
Client Application ID
Display Name
Publisher
Version
Requested Scopes
Protocol Version
```

Examples:

```text
CloudMapped Desktop
MeedyaConverter
MeedyaManager
CloudMapped CLI
```

Do not trust an arbitrary local process merely because it can open a socket.

---

# 22. SCOPED FIRST-PARTY APP PERMISSIONS

Potential scopes include:

```text
endpoint.list
endpoint.use
transfer.submit
transfer.read
transfer.cancel
share.create
provider.metadata.read
```

A host application must not automatically be able to:

- retrieve provider passwords;
- read all stored credentials;
- modify unrelated sync jobs;
- delete arbitrary remote data.

Use least privilege.

---

# 23. SHARED ENDPOINTS VS APP-PRIVATE ENDPOINTS

Support both.

## App-private endpoint

Example:

```text
MeedyaConverter
└── S3 Media Archive
```

Usable only by MeedyaConverter unless explicitly shared.

## CloudMapped shared endpoint

Example:

```text
CloudMapped
└── SFTP Archive
```

May be granted to approved first-party applications.

---

# 24. CROSS-APPLICATION CREDENTIAL SHARING

Never copy raw credentials between applications simply to reuse an endpoint.

Instead share:

- endpoint identity;
- scoped access;
- secure credential reference;

through the CloudMapped service where appropriate.

User must be able to:

- grant;
- inspect;
- revoke;

access.

---

# 25. IMPORTING APP-PRIVATE CONNECTIONS

If a user later installs CloudMapped Desktop, it may offer:

> Import MeedyaConverter's S3 Archive into CloudMapped

or:

> Make this connection available to other MWBM applications.

This must be explicit.

Do not silently migrate credentials.

---

# 26. REUSABLE ENDPOINT MANAGEMENT UI

Where technically appropriate, provide reusable native endpoint-management UI components.

A host application should be able to offer:

```text
Manage Destinations
```

without reimplementing every provider's settings UI.

However:

- host UX remains native to the host application;
- do not force users into a different full-screen product unnecessarily.

---

# 27. NO HOST APP KNOWLEDGE OF RCLONE DETAILS

Host apps should request:

```text
Transfer this item to Endpoint X
```

They should not request:

```text
Run rclone command XYZ with these flags
```

CloudMapped owns backend selection.

This allows:

- rclone replacement;
- native provider migration;
- server-side transfer improvements;

without modifying every consuming app.

---

# 28. MIGRATING EXISTING HOST-APP CLOUD FEATURES

Do not blindly delete existing upload implementations.

For each app:

1. inventory current provider functionality;
2. identify app-specific behaviour;
3. compare to CloudMapped capabilities;
4. create parity tests;
5. build integration adapter;
6. migrate provider plumbing;
7. verify behaviour;
8. deprecate duplicate code;
9. remove duplicate code only after validated replacement.

---

# 29. CORE TRANSFER ARCHITECTURE

Conceptually:

```text
SOURCE ENDPOINT
      ↓
TRANSFER / SYNC INTENT
      ↓
CAPABILITY + POLICY EVALUATION
      ↓
ROUTE PLANNER
      ↓
EXECUTION BACKEND
      ↓
OPTIONAL TRANSFORMS
      ↓
DESTINATION ENDPOINT
      ↓
VERIFICATION
      ↓
SAFE COMMIT
```

---

# 30. ENDPOINT TYPES

Potential endpoint types:

```text
LocalFilesystemEndpoint
ProviderEndpoint
RemoteServerEndpoint
CloudMappedDeviceEndpoint
ServiceEndpoint
```

Examples:

- folder;
- Bunkr;
- S3;
- FTP;
- FTPS;
- SFTP;
- WebDAV;
- another CloudMapped device.

---

# 31. PROVIDER TYPES

Plan architecture for:

- Bunkr;
- S3/S3-compatible;
- WebDAV;
- FTP;
- FTPS explicit;
- FTPS implicit;
- SFTP;
- object storage;
- full cloud drives;
- upload-only services;
- read-only providers;
- future providers;
- mock providers.

SFTP is not FTP-over-SSH.

---

# 32. PROVIDER MANIFEST

Each provider should describe:

- stable ID;
- display name;
- icon;
- provider type;
- authentication;
- terminology;
- capabilities;
- limits;
- retention;
- support URL;
- implementation version;
- provider API provenance;
- CloudMapped provider-spec version;
- health;
- support status.

---

# 33. PROVIDER SUPPORT STATES

Use states such as:

```text
Supported
Certified
Beta
Experimental
Community/Future
Degraded
Temporarily Disabled
Deprecated
Read-only
Retired
```

---

# 34. API PROVENANCE

Document whether an integration uses:

```text
Official documented API
Official undocumented API
Reverse-engineered web/API behaviour
External execution engine
```

Do not hide instability.

---

# 35. PROVIDER CAPABILITIES

Potential capabilities:

- upload;
- download;
- rename;
- move;
- delete;
- trash;
- restore;
- containers;
- nested folders;
- versions;
- share links;
- delta feed;
- push;
- polling;
- multipart;
- resumable upload;
- resumable download;
- ranges;
- provider-side copy;
- provider-side ingest;
- remote checksum;
- chunk repair;
- quota;
- retention information.

---

# 36. EFFECTIVE CAPABILITY MODEL

Keep separate:

1. ProviderCapability
2. PlatformCapability
3. UserEntitlement
4. RemotePolicy

Concept:

```text
ProviderCapability
∩ PlatformCapability
∩ UserEntitlement
∩ RemotePolicy
=
EffectiveCapability
```

---

# 37. PROVIDER LIMITS

Model:

- maximum file size;
- quota;
- bandwidth limits;
- concurrent connections;
- API RPS;
- API RPM;
- hourly/daily limits;
- transfer quotas;
- chunk limits;
- pagination;
- filename limitations;
- prohibited types;
- retention;
- fair use.

---

# 38. LIMIT-PRECEDENCE MODEL

Prefer roughly:

1. live provider response;
2. provider-advertised current capability;
3. MWBM-intAppsAPI compatibility override;
4. built-in conservative fallback.

---

# 39. CENTRAL RATE LIMITING

Central provider/account-aware limiter.

Support:

- Retry-After;
- exponential backoff;
- jitter;
- adaptive concurrency;
- circuit breaker;
- provider cooldown;
- account cooldown.

Avoid retry storms.

---

# 40. INITIAL PROVIDER — BUNKR

Bunkr is the first provider.

Expected semantics currently include:

- albums as top-level folders;
- files as contents;
- album creation through root directory creation if supported;
- no fake nested folders;
- current file-size restrictions must be verified;
- preflight oversize uploads;
- retention/inactivity policy warnings.

Do not:

- bypass CAPTCHA;
- circumvent Cloudflare;
- evade rate limits;
- artificially access data to evade inactivity policy.

---

# 41. BUNKR RESEARCH

Review responsible public sources/tools where useful, including:

- `sn0w12/bunkr-client`;
- `debiplobi/bunkr-uploader`;
- Bunkr functionality in `cyberdrop-client`.

Check licences.

Do not copy incompatible code.

Maintain:

```text
docs/BUNKR_API.md
```

Document:

- endpoint;
- method;
- authentication;
- parameters;
- requests;
- responses;
- pagination;
- rate limits;
- errors;
- source;
- date;
- confidence.

---

# 42. MULTIPLE ACCOUNTS

Data model supports multiple accounts per provider immediately.

Never design:

```text
bunkrAccount
```

as a singleton.

Use:

- connection UUID;
- provider;
- remote account;
- friendly name;
- secure credential reference;
- settings;
- health;
- mount/domain mapping;
- enabled state.

---

# 43. macOS INITIAL IMPLEMENTATION

Initial desktop product:

- native Swift;
- SwiftUI;
- AppKit interoperability where required;
- Apple Silicon primary;
- Universal 2 if low-cost and maintainable;
- direct distribution.

---

# 44. macOS FILE PROVIDER

Use Apple's current replicated File Provider architecture.

Appropriate APIs include:

- `NSFileProviderReplicatedExtension`;
- `NSFileProviderEnumerator`;
- `NSFileProviderEnumerating`;
- `NSFileProviderManager`;
- domains;
- item lookup;
- root enumeration;
- working set;
- change enumeration;
- sync anchors;
- placeholders;
- fetchContents;
- create/modify/delete;
- content versions;
- metadata versions;
- `signalEnumerator`.

---

# 45. NO FUSE AS PRIMARY macOS SOLUTION

Do not use:

- macFUSE;
- kernel extensions;
- FUSE mount;

as primary Finder integration unless File Provider demonstrably cannot satisfy a documented requirement.

---

# 46. DIRECT SAVE ACCEPTANCE

Test direct saves from real apps.

Include:

- TextEdit;
- Preview;
- Finder;
- Microsoft Office where available;
- representative image editors.

Support atomic save patterns involving:

- temp file;
- rename;
- replacement.

---

# 47. DO NOT UPLOAD ACTIVE WRITES

Required state model concept:

```text
ACTIVE
→ QUIESCING
→ STABLE
→ UPLOADABLE
```

Use native coordination/version mechanisms.

Do not merely:

```text
wait 2 seconds
```

and assume stability.

---

# 48. WINDOWS ROADMAP

Windows 11:

- x64;
- ARM64.

Use current:

- Cloud Files API;
- Cloud Filter API;
- sync roots;
- hydration;
- placeholders;
- Explorer integration.

Use current native Windows UI framework/design guidance at implementation time.

---

# 49. LINUX ROADMAP

Use appropriate Linux-native filesystem integration, likely FUSE where appropriate.

Plan initially around:

- Ubuntu;
- Debian;
- Fedora;
- x86_64;
- ARM64.

Linux server/headless operation is important.

---

# 50. MOBILE ROADMAP

Future:

## iOS/iPadOS

Use native Files/File Provider.

## Android

Use:

- Storage Access Framework;
- DocumentsProvider.

Not an initial release requirement.

---

# 51. NATIVE DESIGN

CloudMapped must feel native on each OS.

Do not force pixel-identical UI across platforms.

---

# 52. CURRENT DESIGN GUIDANCE

Apple:

- current Human Interface Guidelines;
- native SwiftUI/AppKit;
- current Apple visual design language.

At time of writing, current Apple design includes Liquid Glass.

Do not hard-code this forever.

Windows:

- current native Windows/Fluent guidance.

Linux:

- respect GNOME/KDE/system conventions.

---

# 53. DEFAULT UX

Default experience should be:

- simple;
- clear;
- friendly;
- uncluttered;
- accessible.

A user should be able to:

- add provider;
- choose destination;
- upload;
- create sync;

without understanding transfer internals.

---

# 54. ADVANCED / EXPERT MODE

Use progressive disclosure.

Conceptually:

```text
Normal
↓
Advanced
↓
Expert
```

Expert controls may include:

- transfer concurrency;
- connection concurrency;
- provider/API limits;
- chunks;
- verification;
- retry;
- routes;
- execution engines;
- bandwidth;
- schedules;
- encryption;
- service behaviour;
- diagnostics.

---

# 55. RECOMMENDED DEFAULTS

Prefer:

```text
Automatic
Recommended
Balanced
```

over presenting arbitrary numbers.

Always allow:

**Reset to Recommended Defaults**

Expert mode must not allow casual disabling of critical security/data-integrity safeguards.

---

# 56. TRANSFER PROFILES

Examples:

```text
Balanced
Maximum Performance
Low Bandwidth
Overnight
Battery Friendly
Business Secure
Custom
```

---

# 57. BANDWIDTH MANAGEMENT

Independent:

- upload;
- download.

Scopes:

- global;
- provider;
- account;
- job.

Support:

```text
Automatic
Unlimited
Custom
```

---

# 58. SCHEDULES

Support 7×24 schedules.

Windows may be:

- unrestricted;
- throttled;
- paused.

Handle:

- DST;
- timezone changes;
- travelling devices;
- missed windows;
- sleep/wake.

---

# 59. NETWORK AWARENESS

Where platform supports:

- metered;
- constrained;
- expensive;
- Low Data Mode;
- hotspot;
- Ethernet;
- VPN.

Allow user policy.

---

# 60. RESOURCE AWARENESS

Optionally react to:

- Low Power Mode;
- battery;
- CPU pressure;
- memory pressure;
- thermal state;
- disk-space pressure.

---

# 61. CONCURRENCY

Allow:

```text
Automatic
1
2
4
8
16
32
...
Custom
Unlimited
```

Custom values may be very high.

Effective concurrency is constrained by:

```text
User Limit
∩ Provider Limit
∩ Remote Policy
∩ Safe System Resources
```

---

# 62. CONCURRENCY DIMENSIONS

Distinguish:

- files;
- uploads;
- downloads;
- HTTP requests;
- FTP connections;
- SFTP sessions;
- chunks;
- verification.

---

# 63. PRIORITY AND FAIRNESS

Priority classes:

```text
Interactive
Normal
Background
Maintenance
```

Interactive saves should not sit behind massive jobs.

Ensure fairness across:

- providers;
- accounts;
- jobs.

---

# 64. TRANSFER PREFLIGHT

Before transfer validate where possible:

- source stability;
- authentication;
- entitlement;
- policy;
- provider status;
- file size;
- filename;
- quota;
- destination;
- duplicate policy;
- encryption key;
- local temporary space.

---

# 65. DURABLE TRANSFER JOURNAL

Potential states:

```text
queued
validating
waitingForPolicy
waitingForNetwork
waitingForSourceStability
transferring
finalising
verifying
committing
committed
paused
retryableFailure
terminalFailure
cancelled
```

Persist across:

- UI crash;
- service restart;
- worker restart;
- reboot;
- network loss.

---

# 66. IDEMPOTENCY

Every retry-sensitive operation must have an idempotency/reconciliation strategy.

Do not blindly repeat uncertain operations.

---

# 67. UPLOAD METHODS

Capability-driven:

```text
FULL
RESUMABLE_FULL
MULTIPART
DELTA
BLOCK_DELTA
SERVER_COMPOSE
```

Bound memory.

---

# 68. DOWNLOADS

Support:

- streaming;
- secure temporary files;
- range/resume;
- cancellation;
- signed URL refresh;
- progress;
- retries.

---

# 69. DELTA VS MULTIPART

Do not conflate:

- multipart;
- resume;
- true changed-block delta.

Use correct terminology.

---

# 70. INTEGRITY VERIFICATION

Verification options:

```text
Automatic / Provider Recommended
Basic
Standard
Strong
Maximum
```

Possible evidence:

- size;
- ETag where meaningful;
- MD5;
- SHA;
- CRC;
- provider checksum;
- remote hash;
- read-back.

---

# 71. AUTOMATIC REPAIR

If verification fails:

1. ensure source unchanged;
2. identify affected segment if possible;
3. partial repair if supported;
4. otherwise safe full retry;
5. verify;
6. bounded retries;
7. terminal failure.

---

# 72. CONTENT COMPARISON

Use layered comparison:

1. stable IDs/version;
2. metadata version;
3. size;
4. timestamps;
5. provider checksum;
6. local checksum;
7. chunk map.

Avoid unnecessary hashing.

---

# 73. FILE IDENTITY

Never use path alone.

Track:

- CloudMapped item UUID;
- provider;
- account;
- remote ID;
- logical item;
- parent;
- content generation;
- metadata generation;
- checksum state.

---

# 74. FILESYSTEM SEMANTICS

Handle:

- Unicode;
- case;
- reserved names;
- invalid characters;
- path limits;
- whitespace;
- duplicates;
- ACLs;
- permissions;
- xattrs;
- Finder tags;
- resource forks;
- timestamps;
- symlinks;
- sparse files.

---

# 75. SYMLINKS

Safe policy:

```text
Ignore
Copy link where possible
Follow
```

Never escape intended sync boundary accidentally.

---

# 76. SYNC TYPES

Support:

```text
COPY
ONE-WAY SYNC
TWO-WAY SYNC
MIRROR
BACKUP-STYLE COPY
```

Deletion semantics must be explicit.

---

# 77. SELECTIVE SYNC

Support include/exclude patterns.

Examples:

```text
.git
node_modules
.DS_Store
*.tmp
*.part
```

---

# 78. CONFLICTS

Handle:

- simultaneous edits;
- deletion/modify;
- rename collision;
- case conflicts;
- duplicate retry.

Safe default:

**Keep Both**

---

# 79. DESTRUCTIVE CHANGE PROTECTION

Detect:

- mass deletion;
- mass rename;
- suspicious extension changes;
- mass rewrite;
- abnormal entropy changes.

Pause propagation where suspicious.

---

# 80. SAFE DELETE

Prefer:

- trash;
- recycle bin;
- provider version;
- quarantine;
- delayed delete;

where available.

---

# 81. DRY-RUN / PLAN PREVIEW

Use real planner.

Show:

- uploads;
- downloads;
- deletes;
- conflicts;
- bytes;
- temporary space;
- verification;
- encryption;
- provider status.

---

# 82. ACTIVITY HISTORY

Record:

- transfer;
- rename;
- delete;
- conflict;
- retry;
- repair;
- verification;
- client app;
- route;
- provider;
- endpoint.

---

# 83. EXPLAINABILITY

CloudMapped should answer:

> Why did this happen?

For:

- throttling;
- pauses;
- route selection;
- feature denial;
- provider errors;
- destructive protection.

---

# 84. ENDPOINT-TO-ENDPOINT TRANSFERS

Future examples:

```text
S3 → S3
Bunkr → SFTP
SFTP → S3
WebDAV → S3
FTP → FTP
Device → Device
```

Do not relay through local machine unnecessarily.

---

# 85. ROUTE PLANNER

Potential order:

1. provider-native server-side copy;
2. provider remote ingest;
3. secure direct server-to-server;
4. direct P2P;
5. encrypted relay;
6. local relay.

Consider:

- capability;
- security;
- privacy;
- speed;
- cost;
- bandwidth;
- data residency;
- verification.

---

# 86. ROUTE PREFERENCES

Potential user preferences:

```text
Balanced
Fastest
Cheapest
Minimise Local Bandwidth
```

---

# 87. FTP / FTPS

Support:

- FTP;
- explicit FTPS;
- implicit FTPS;
- active/passive where needed;
- server feature detection;
- certificate validation;
- configurable ports.

Plain FTP should show a security warning.

---

# 88. FXP

Use only where:

- both servers support it;
- security permits;
- network permits.

Never downgrade TLS to make FXP work.

---

# 89. SFTP

Support:

- password;
- SSH keys;
- host-key verification;
- configurable ports;
- keepalive;
- resume.

Do not silently accept host-key changes.

---

# 90. SFTP SERVER-TO-SERVER

SFTP has no generic FXP.

Potential remote:

- rsync;
- scp;

requires explicit authorised SSH execution capability.

---

# 91. DEVICE-TO-DEVICE

Plan:

```text
Mac ↔ Windows
Mac ↔ Linux
Windows ↔ Linux
```

Prefer:

- LAN direct;
- authenticated P2P;
- E2E encryption;
- encrypted relay fallback.

---

# 92. DEVICE IDENTITY

Use:

- random installation UUID;
- device name;
- OS;
- optional keypair;
- revocation;
- registration state.

---

# 93. DESTINATION ENCRYPTION

Encryption is a transform.

Do not create separate encrypted provider implementations.

Concept:

```text
Source
↓
Encryption Transform
↓
Provider
```

---

# 94. ENCRYPTION PRIVACY

Potential:

- content;
- filenames;
- directories;
- metadata;
- padding.

---

# 95. KEY MANAGEMENT

Plan for:

- master key;
- wrapped keys;
- vault/account key;
- file key;
- recovery key;
- rotation;
- future organisation recovery.

---

# 96. CRYPTOGRAPHY

Use:

- current reviewed algorithms;
- authenticated encryption;
- platform-native crypto where suitable;
- mature libraries.

No custom cryptography.

---

# 97. ENCRYPTION + CHUNKING

Design encryption so resumability/delta/partial repair remain practical where possible.

---

# 98. TRANSFORM PIPELINE

Potential:

```text
Encryption
Compression
Chunking
Hashing
Filename Mapping
Future Deduplication
```

Only implement justified transforms.

---

# 99. COMPONENT REUSE

Before bespoke implementation:

1. OS-native API?
2. mature maintained dependency?
3. custom implementation?

Record major choices.

---

# 100. RCLONE

Strong candidate for:

- providers;
- transfers;
- checksums;
- sync;
- provider-to-provider;
- bandwidth;
- multipart;
- retries.

CloudMapped owns orchestration.

---

# 101. EXECUTION BACKENDS

Possible:

```text
NativeExecutor
RcloneExecutor
RsyncExecutor
FXPExecutor
ProviderServerSideExecutor
PeerToPeerExecutor
RelayExecutor
```

---

# 102. RCLONE SECURITY

If bundled:

- known version;
- known path;
- hash/signature;
- security monitoring;
- no public RC API;
- restricted IPC;
- ephemeral credentials/config.

---

# 103. RSYNC

Evaluate for remote/block-level functionality.

Do not bundle automatically without current legal/security review.

---

# 104. NEVER EXECUTE RANDOM PATH BINARIES

Do not trust first executable on `$PATH`.

Bundled:

- known location;
- known version;
- known hash.

External:

- explicit discovery;
- version validation.

---

# 105. THIRD-PARTY REGISTRY

Maintain:

```text
docs/DEPENDENCIES.md
THIRD_PARTY_NOTICES.md
```

Track:

- component;
- purpose;
- version;
- licence;
- source;
- bundled/external;
- platforms;
- security updates;
- replacement strategy.

---

# 106. BACKGROUND EXECUTION

Two conceptual layers:

## User Session Agent

Handles:

- File Provider;
- desktop session;
- UI-linked interactions;
- notifications;
- menu bar.

## System/Background Transfer Service

Handles:

- sync;
- transfers;
- schedules;
- retries;
- first-party app jobs;
- verification;
- provider-to-provider operations;
- device sync.

---

# 107. SERVICE WITHOUT LOGIN

CloudMapped transfer/sync functionality should be capable of running when no user is interactively logged in, subject to credential/access configuration.

---

# 108. macOS SERVICE

Use current appropriate Apple-supported mechanisms such as:

- ServiceManagement;
- launchd;
- XPC;

depending on component requirements.

File Provider remains user-session scoped where OS requires.

---

# 109. WINDOWS SERVICE

Use Windows Service architecture.

---

# 110. LINUX SERVICE

Use system-level `systemd` or appropriate current mechanism.

---

# 111. SERVICE CREDENTIAL SCOPE

Distinguish:

```text
User Credential
Service Credential
```

Never bypass user Keychain/security protections merely for background execution.

---

# 112. LEAST PRIVILEGE

Do not run entire engine as root/SYSTEM.

Privileged operations should be isolated.

---

# 113. MULTI-USER ISOLATION

Jobs should record:

- owning user;
- submitting app;
- credential scope;
- source permission;
- destination grant.

---

# 114. SECURE IPC

Use platform-appropriate authenticated local IPC.

Possible:

- XPC;
- Unix-domain sockets;
- Windows named pipes.

Avoid unauthenticated localhost management servers.

---

# 115. CLI

Provide a headless CLI.

Potential commands:

```text
cloudmapped status
cloudmapped endpoints
cloudmapped providers
cloudmapped jobs
cloudmapped transfer submit
cloudmapped transfer status
cloudmapped transfer cancel
cloudmapped sync run
cloudmapped pause
cloudmapped resume
cloudmapped verify
```

---

# 116. CLI HUMAN AND MACHINE MODES

Support:

- human-readable CLI;
- JSON machine output;
- stable exit codes;
- non-interactive mode;
- progress/event stream.

---

# 117. CLI SECRET SAFETY

Never design:

```text
--password mysecret
```

as the preferred credential mechanism.

Command-line arguments can leak.

Prefer:

- credential references;
- secure prompts;
- pipes;
- authenticated service IPC;
- OS credential stores.

---

# 118. CLOUDMAPPED SERVER / NAS FUTURE

Future headless CloudMapped Service may run on:

- Linux server;
- Windows Server;
- NAS-like systems.

Possible management:

- CLI;
- secure web UI;
- CloudMapped Desktop;
- Business control plane.

---

# 119. UPDATE MANAGEMENT

CloudMapped requires:

- manual Check for Updates;
- automatic check;
- optional auto-download;
- optional auto-install;
- release notes;
- deferral;
- urgent/security update handling;
- staged rollout;
- revoked builds.

---

# 120. UPDATE CHANNELS

Use:

```text
Alpha
Beta
Release Candidate
Stable
```

Never silently move a user between channels.

---

# 121. UPDATE POLICY VS TRANSPORT

Concept:

```text
MWBM-intAppsAPI
      ↓
Update Policy
      ↓
CloudMapped Update Manager
      ↓
Platform-specific update transport
```

---

# 122. macOS UPDATER

Evaluate an appropriate secure direct-distribution updater such as a current version of Sparkle.

Do not make the architectural specification permanently dependent on it until verified.

---

# 123. UPDATE TRANSACTION

Concept:

```text
Download
↓
Verify Signature
↓
Verify Checksum / Provenance
↓
Check Compatibility
↓
Checkpoint Jobs
↓
Pause/Drain
↓
Install
↓
Migrate
↓
Health Check
↓
Resume
```

---

# 124. EMBEDDED RUNTIME UPDATE OWNERSHIP

If CloudMapped Runtime is shipped inside:

```text
MeedyaConverter.app
```

then MeedyaConverter's own update/install pipeline owns that embedded runtime.

The runtime must not independently rewrite components inside another application's signed bundle.

---

# 125. SHARED SERVICE UPDATE OWNERSHIP

A shared CloudMapped Agent/Service manages its own approved update lifecycle.

Host applications should negotiate compatibility rather than replacing the service ad hoc.

---

# 126. FALLBACK WHEN SHARED SERVICE IS TOO OLD

If:

```text
Installed Agent:
protocol v2

Host App requires:
protocol >= v4
```

the host should:

1. determine whether service can be safely updated;
2. otherwise use compatible bundled runtime;
3. explain any missing enhanced background features.

Do not simply fail the entire advertised feature.

---

# 127. UPDATE COMPATIBILITY TESTING

CI must test:

- current → current;
- old runtime → new client;
- new runtime → old supported client;
- migration from older DB/config versions;
- failure/rollback.

---

# 128. MACOS DIRECT DISTRIBUTION

Use:

- Developer ID;
- Hardened Runtime;
- notarisation;
- stapling;
- Gatekeeper validation.

Prefer sandbox where practical.

---

# 129. PACKAGE FORMATS

## macOS

- DMG;
- PKG if justified.

## Windows

- MSIX;
- MSI;
- signed installer where appropriate.

## Linux

- deb;
- rpm;
- AppImage;
- possibly Flatpak.

---

# 130. MENU BAR

Optional:

- status;
- transfer activity;
- pause/resume;
- settings;
- open app.

---

# 131. TOUCH BAR

Optional enhancement for compatible Macs.

Never make required functionality Touch-Bar-only.

---

# 132. FINDER ACTIONS

Where supported:

- View Online;
- Copy Share Link;
- Refresh;
- Download;
- Keep Downloaded.

Do not expose temporary signed URLs as durable share links.

---

# 133. MAIN CLOUDMAPPED UI

Potential navigation:

```text
Overview
Accounts / Connections
Storage
Activity
Sync
Jobs
Providers
Security
Settings
Diagnostics
About
```

---

# 134. SYNC HEALTH DASHBOARD

Possible:

```text
6 storage connections healthy
4 sync jobs current
2 transfers active
SFTP rate limited
Background service running
Last integrity verification successful
```

---

# 135. ACCESSIBILITY

Definition of Done includes:

- VoiceOver;
- Voice Control where appropriate;
- keyboard navigation;
- focus;
- labels;
- high contrast;
- text scaling;
- Reduce Motion;
- Reduce Transparency;
- non-colour-only status;
- dark/light.

---

# 136. ACCESSIBILITY PROFILES

Composable options:

```text
Follow System
High Contrast
Colour Vision Friendly
Dyslexia Friendly
Custom
```

---

# 137. DYSLEXIA-FRIENDLY OPTIONS

Potential:

- spacing;
- line spacing;
- less dense layouts;
- clear grouping;
- avoid excessive italics;
- avoid excessive uppercase;
- sensible line lengths;
- optional suitable open-licensed font.

---

# 138. INTERNATIONALISATION

Internal formats canonical.

Presentation localised.

Do not store locale-formatted dates/numbers as business state.

---

# 139. CLOUDMAPPED IDENTITY

Separate:

```text
CloudMapped Account
↓
Entitlements
↓
Devices
↓
Provider Connections
```

Provider accounts are not CloudMapped accounts.

---

# 140. LICENSING

Plan for possible:

- free;
- monthly;
- annual;
- perpetual;
- add-ons;
- provider packs;
- Business seats;
- bundled first-party entitlement.

Do not hard-code prices.

---

# 141. GRANULAR ENTITLEMENTS

Examples:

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

---

# 142. FIRST-PARTY APP ENTITLEMENT MODEL

Do not assume that a MeedyaConverter user needs a separate CloudMapped licence.

Architecture must support:

```text
CloudMapped consumer entitlement

Host-app bundled entitlement

Business entitlement

Internal/promotional entitlement
```

Commercial policy remains a decision gate.

---

# 143. REVENUECAT / BILLING

RevenueCat is a potential initial integration.

Keep behind:

```text
CloudMapped Licensing Service
↓
Billing / Entitlement Adapter
↓
RevenueCat / future provider
```

---

# 144. OFFLINE ENTITLEMENT STATE

Cache signed/validated entitlement snapshots.

Temporary licensing outage must not make already-authorised storage inaccessible.

---

# 145. MWBM-intAppsAPI

Use:

```text
https://github.com/MWBMPartners/MWBM-intAppsAPI
```

as remote policy/control plane.

Potential uses:

- feature flags;
- provider enable/disable;
- compatibility;
- emergency kill switch;
- release channels;
- minimum version;
- staged rollout;
- provider degradation;
- entitlement requirement metadata;
- runtime compatibility.

---

# 146. POLICY VS LICENCE

Remote policy answers:

> Is this operationally available?

Licence answers:

> Does this user/app possess the entitlement?

Keep separate.

---

# 147. REMOTE POLICY SECURITY

Remote policy must never be able to issue arbitrary commands such as:

- delete local user data;
- extract passwords;
- export encryption keys;
- run arbitrary shell commands.

---

# 148. LAST-KNOWN-GOOD POLICY

Cache validated remote policy.

MWBM infrastructure outage should not randomly break safe existing operations.

---

# 149. PROVIDER HEALTH

States:

```text
Healthy
Degraded
Rate Limited
Authentication Required
Maintenance
API Incompatible
Disabled Remotely
Deprecated
Retired
```

---

# 150. AUTOMATED PROVIDER COMPATIBILITY

Future dedicated test accounts may run compatibility probes.

Never test against customer content.

---

# 151. PROVIDER CONFORMANCE

Maintain formal provider tests.

Include:

- auth;
- invalid auth;
- pagination;
- upload;
- download;
- rename;
- delete;
- interruption;
- quota;
- Unicode;
- max size;
- rate limits;
- corruption.

---

# 152. TEST PROVIDERS

Implement:

```text
MockProvider
SlowProvider
RateLimitedProvider
FlakyProvider
CorruptingProvider
EventuallyConsistentProvider
DuplicateNameProvider
ChangingAPIProvider
```

---

# 153. PROVIDER SPECIFICATION

Maintain:

```text
docs/PROVIDER_SPECIFICATION.md
```

Version separately.

Built-in providers first.

Arbitrary executable third-party plugins are not required for v1.

---

# 154. PERSISTENCE

SQLite is a reasonable default.

Use:

- migrations;
- transactions;
- WAL where appropriate;
- corruption handling;
- schema versions.

---

# 155. POTENTIAL DATABASE ENTITIES

Include:

- users;
- devices;
- client applications;
- endpoint grants;
- provider connections;
- endpoints;
- remote items;
- sync anchors;
- content versions;
- metadata versions;
- transfers;
- sync jobs;
- conflicts;
- profiles;
- policy;
- entitlement cache;
- history.

---

# 156. DATABASE RECOVERY

Metadata corruption must not result in destructive guesses.

Support:

- snapshots;
- recovery;
- rebuild;
- provider reconciliation.

---

# 157. CONFIGURATION SCHEMAS

Version and validate:

- provider config;
- profiles;
- jobs;
- endpoint config;
- integration messages;
- export format.

Unknown incompatible versions fail safely.

---

# 158. CONFIG EXPORT

Support non-secret export of:

- jobs;
- profiles;
- provider settings;
- preferences.

Credentials require separate secure migration design.

---

# 159. THREAT MODEL

Maintain:

```text
docs/THREAT_MODEL.md
```

Threats include:

- hostile remote provider;
- malformed metadata;
- path traversal;
- credential theft;
- MITM;
- helper compromise;
- CI compromise;
- updater compromise;
- IPC spoofing;
- malicious local client;
- privilege escalation;
- ransomware propagation;
- supply-chain compromise.

---

# 160. HARD SECURITY RULES

Never:

- disable TLS validation;
- ignore SSH host-key mismatch silently;
- log credentials;
- store plaintext secrets;
- embed production server secrets;
- trust remote filenames;
- execute arbitrary shell strings casually.

---

# 161. STRUCTURED LOGGING

Categories may include:

```text
app
fileprovider
provider
transfer
sync
routing
database
auth
service
integration
policy
update
```

Redact sensitive data.

---

# 162. DIAGNOSTICS

One-click diagnostics package may include:

- app/runtime version;
- build;
- SHA;
- channel;
- OS;
- architecture;
- providers;
- helpers;
- service status;
- recent redacted errors.

---

# 163. TEMPORARY VERBOSE DIAGNOSTICS

Allow time-limited provider/job-specific support logging.

Automatically expire.

Still redact credentials.

---

# 164. PRIVACY

No behavioural analytics by default.

Crash reporting should be transparent/configurable.

Collect only necessary data.

---

# 165. PROXY SUPPORT

Plan for:

- HTTP/HTTPS proxy;
- authenticated proxy;
- PAC where practical;
- IPv6;
- VPN changes;
- restrictive corporate networks.

---

# 166. SLEEP / WAKE

Transfers should safely respond to:

- sleep;
- wake;
- Wi-Fi changes;
- Ethernet;
- hotspot;
- VPN reconnect;
- IP change.

---

# 167. DISK SPACE

Preflight temporary/local space where practical.

Do not silently exhaust disk.

---

# 168. PARTIAL FILE RECOVERY

After restart:

```text
Resume if safe
Retry if safe
Quarantine if uncertain
Delete only if proven obsolete
```

---

# 169. CRASH TESTING

Kill processes during:

- upload;
- download;
- sync;
- verification;
- encryption;
- provider-side copy.

Reconcile state.

---

# 170. FAULT INJECTION

Test:

- DNS failures;
- 429;
- 500;
- 503;
- timeout;
- token expiry;
- quota;
- disk full;
- worker crash;
- DB lock;
- checksum mismatch;
- local-source changes;
- clock skew.

---

# 171. FUZZ TESTING

Fuzz:

- paths;
- filenames;
- Unicode;
- provider JSON;
- URLs;
- metadata;
- encrypted metadata;
- numeric boundaries.

---

# 172. LIVE DATABASE / VM WARNING

Warn that file sync is not automatically a safe backup mechanism for:

- live databases;
- VM disks;
- active mail databases;
- transactional workloads.

---

# 173. COST-AWARE ROUTING

Where provider cost is known, route selection may consider:

- API cost;
- egress;
- destination cost.

Do not present stale estimates as guaranteed.

---

# 174. DATA RESIDENCY

Preserve endpoint region where known.

Future Business policy may support:

```text
EU only
No third-party relay
Approved endpoint list
```

---

# 175. SECURITY PROFILES

Possible:

```text
Standard
Verified
Encrypted
Business Secure
Custom
```

---

# 176. JOB VALIDATION

Before unattended execution validate:

- source;
- destination;
- credentials;
- policy;
- entitlement;
- quota;
- route;
- service permission;
- encryption keys.

---

# 177. PORTABLE JOB DEFINITIONS

Jobs should be:

- serialisable;
- versioned;
- exportable;
- portable.

---

# 178. PROVIDER RETIREMENT

Lifecycle:

```text
Supported
Deprecated
Read-only
No New Connections
Retired
```

Provide migration guidance.

---

# 179. STORAGE MIGRATION WIZARD

Future examples:

```text
WebDAV → S3
SFTP A → SFTP B
Bunkr A → Bunkr B
Unencrypted → Encrypted Endpoint
```

---

# 180. ORGANISATION FUTURE

Plan:

```text
Organisation
├── Users
├── Roles
├── Devices
├── Applications
├── Endpoints
├── Jobs
├── Security Policies
├── Encryption Policies
└── Audit
```

---

# 181. MANAGED DEPLOYMENT

Avoid blocking future:

- MDM;
- Intune;
- silent install;
- enterprise scripts;
- Linux package deployment.

---

# 182. GITHUB IS PART OF PROJECT STATE

Maintain:

- Issues;
- Project;
- Milestones;
- Wiki;
- Actions;
- Releases;
- PRs;
- repository docs.

---

# 183. REQUIRED REPOSITORY FILES

Maintain:

```text
README.md
LICENSE.md
SECURITY.md
CHANGELOG.md
CONTRIBUTING.md
SUPPORT.md
THIRD_PARTY_NOTICES.md
```

Consider `CODE_OF_CONDUCT.md`.

---

# 184. PRESERVE THIS ORIGINAL PROJECT-PLAN PROMPT

This is mandatory.

When an AI agent first receives this prompt in the CloudMapped repository, preserve a **verbatim, unaltered copy** before substantial implementation.

For Claude Code:

```text
.claude/PROJECT_PLAN_ORIGINAL.md
```

For Codex:

```text
.openai/PROJECT_PLAN_ORIGINAL.md
```

and/or:

```text
.codex/PROJECT_PLAN_ORIGINAL.md
```

according to active repository convention.

If both `.openai/` and `.codex/` are actively maintained, preserve a copy in both.

---

# 185. ORIGINAL PROMPT IS IMMUTABLE HISTORY

Do not continually edit:

```text
PROJECT_PLAN_ORIGINAL.md
```

to make it match later changes.

It is historical evidence of the instructions supplied.

Optionally store its SHA-256.

---

# 186. LIVING PROJECT PLAN

Separately maintain the current evolving specification, for example:

```text
PROJECT_PLAN.md
```

or:

```text
docs/PROJECT_PLAN.md
```

The living plan incorporates:

- later user decisions;
- approved design changes;
- verified implementation discoveries.

---

# 187. PROMPT SUPERSESSION

If the user later provides a fully revised replacement prompt:

- preserve the old original;
- preserve the newly supplied prompt as another versioned source document;
- mark which one supersedes which;
- update living plan.

Never rewrite history.

---

# 188. DOCUMENTATION SET

Maintain as appropriate:

```text
docs/ARCHITECTURE.md
docs/BUNKR_API.md
docs/FILE_PROVIDER.md
docs/TRANSFER_MODEL.md
docs/SYNC_MODEL.md
docs/ENDPOINTS.md
docs/ROUTING.md
docs/CAPABILITY_MODEL.md
docs/PROVIDER_SPECIFICATION.md
docs/PROVIDER_CONFORMANCE.md
docs/DATABASE.md
docs/FILESYSTEM_SEMANTICS.md
docs/SECURITY.md
docs/THREAT_MODEL.md
docs/LICENSING.md
docs/DEPENDENCIES.md
docs/UPDATES.md
docs/SERVICE_ARCHITECTURE.md
docs/INTEGRATION_SDK.md
docs/CLI.md
docs/FIRST_PARTY_INTEGRATION.md
docs/TESTING.md
docs/TROUBLESHOOTING.md
docs/PLATFORM_PORTABILITY.md
docs/DIRECT_DISTRIBUTION.md
```

---

# 189. ADRS

Use:

```text
docs/adr/
```

Important decisions include:

- Apple File Provider;
- provider model;
- endpoint model;
- route model;
- background service;
- CloudMapped Runtime separation;
- first-party integration architecture;
- rclone;
- encryption;
- update system;
- intAppsAPI.

Supersede ADRs rather than erasing history.

---

# 190. GITHUB WIKI

Maintain actively.

Preferred:

- repo `/docs` = canonical technical documentation;
- Wiki = browsable published/summarised documentation.

Avoid contradictory sources of truth.

---

# 191. ISSUE RECONCILIATION

Regularly inspect:

- open Issues;
- closed Issues.

Compare to:

- actual code;
- tests;
- CI;
- architecture.

Close only when verified.

Reopen regressions.

---

# 192. PROJECT MANAGEMENT

GitHub Project should track fields such as:

- status;
- priority;
- category;
- complexity;
- release;
- platform;
- provider;
- risk.

---

# 193. MILESTONES

Use Milestones for genuine release/development groups.

Exact Alpha milestone sequence may evolve.

---

# 194. BRANCH STRATEGY

Core branches strictly:

```text
alpha
↓
beta
↓
release-candidate
↓
main
```

---

# 195. ONE WORKING BRANCH

Only one additional active:

```text
working/*
```

branch.

Do not create dozens of feature branches.

---

# 196. NO PR PER TASK

Do not create stacked PRs.

Use coherent commits on working branch.

Eventually:

```text
working/* → alpha
```

Then:

```text
alpha → beta
beta → release-candidate
release-candidate → main
```

---

# 197. AFTER EVERY LOGICAL TASK

Perform:

1. tests;
2. static analysis;
3. security checks;
4. requirement verification;
5. Issues;
6. Project;
7. Milestone;
8. docs;
9. Wiki;
10. `.claude/`;
11. `.openai/` / `.codex/`;
12. handoff;
13. commit;
14. push;
15. monitor CI;
16. inspect failures;
17. fix;
18. repush;
19. continue until green or real external blocker.

---

# 198. HANDOFF

Continuously maintain:

- current branch;
- recent commits;
- completed work;
- tests;
- CI;
- Issues;
- known defects;
- decisions;
- unresolved investigation;
- next steps;
- blockers.

---

# 199. AGENT CONTEXT

Maintain actual project context in:

```text
.claude/
.openai/
.codex/
```

according to repository convention.

Do not let AI context contradict actual code.

---

# 200. NEW-WORK REVIEW

Regularly review:

- entire codebase;
- Issues;
- Project;
- Milestones;
- architecture;
- tests;
- dependencies;
- CI;
- security;
- handoff.

Identify:

```text
Recommended Now
Security / Technical Debt
Bug / Regression
Reliability / Data Integrity
Accessibility
Testing / Quality
CI / Build / Release
Documentation / Developer Experience
Performance
UX
Provider Enhancement
Architecture
Product Enhancement
Longer-Term
```

---

# 201. AUTONOMOUS SAFE WORK

Agents should autonomously fix:

- security defects;
- data-loss risks;
- correctness;
- regressions;
- CI;
- dependency vulnerabilities;
- accessibility defects;
- test gaps;
- docs drift;
- obvious maintainability problems.

---

# 202. USER APPROVAL REQUIRED

Ask before:

- major product feature;
- major UX redesign;
- pricing;
- tier design;
- paid/free gating;
- breaking APIs;
- destructive DB migrations;
- major provider roadmap change;
- incompatible architecture.

Recommend a preferred option.

Continue unrelated safe work.

---

# 203. DEVELOPMENT ENVIRONMENT

Primary editor:

**VS Code**

Use Xcode where required for:

- project/targets;
- File Provider;
- capabilities;
- entitlements;
- signing;
- App Groups;
- Keychain groups;
- archives;
- notarisation.

---

# 204. `.gitignore`

Precisely ignore:

- DerivedData;
- xcuserdata;
- builds;
- caches;
- secrets;
- signing credentials;
- API tokens;
- local DB/test files;
- diagnostics;
- temporary transfers.

Do not broadly ignore useful source.

---

# 205. CODE QUALITY

Use modern Swift practices:

- async/await;
- actors where appropriate;
- strict concurrency;
- clear ownership.

Avoid:

- force unwraps;
- `try!`;
- unsafe globals;
- god objects;
- unnecessary shell execution.

---

# 206. CROSS-PLATFORM ARCHITECTURE

Do not force Rust/C++/Electron into initial CloudMapped merely for future portability.

Maintain platform-independent specifications.

Use the most appropriate implementation language per platform if necessary.

---

# 207. MEEDYASUITE-CORE IS AN INTEGRATION LAYER, NOT A CLOUDMAPPED IMPLEMENTATION

CloudMapped's generic technology must not become dependent on the Meedya product family.

Correct dependency direction:

```text
CloudMapped Technology
        ↑
Integration Contract
        ↑
MeedyaSuite-core Connector
        ↑
Meedya Applications
```

Not:

```text
CloudMapped
↓
MeedyaSuite-core
```

for core storage functionality.

---

# 208. CROSS-REPOSITORY INTEGRATION POLICY

When integrating CloudMapped into another MWBM repository:

1. inspect actual repository architecture;
2. inventory existing storage functionality;
3. create cross-repo integration Issue;
4. define compatible runtime/protocol requirements;
5. integrate through shared contract;
6. avoid source copying;
7. test;
8. document;
9. coordinate releases.

---

# 209. REFERENCE FIRST-PARTY INTEGRATION

MeedyaConverter is a good representative future integration because it already produces media files that may need remote storage.

Use it as a controlled proving ground once CloudMapped Integration SDK is stable enough.

Do not modify MeedyaConverter prematurely before the reusable contract is sound.

---

# 210. MACHINE INTEGRATION TESTS

Create test clients for:

- service discovery;
- runtime fallback;
- protocol negotiation;
- capability negotiation;
- endpoint listing;
- endpoint permission;
- job submission;
- progress;
- cancellation;
- app exit;
- durable completion;
- receipts;
- denied scope;
- incompatible shared runtime.

---

# 211. UI INTEGRATION TESTS

Verify a first-party application can provide:

```text
Upload to remote storage
```

without:

- separately installing CloudMapped Desktop;
- asking the user to open a Terminal;
- manually configuring rclone;
- providing credentials on command line.

---

# 212. AUTOMATED BUILD / PACKAGE SYSTEM

Required.

Branch/channel mapping:

```text
working/*
→ dev artifact

alpha
→ Alpha

beta
→ Beta

release-candidate
→ RC

main + stable tag
→ Stable
```

---

# 213. SEMVER

Examples:

```text
1.4.0-alpha.37
1.4.0-beta.12
1.4.0-rc.3
1.4.0
```

---

# 214. BUILD IDENTIFICATION

Embed:

- version;
- build;
- Git SHA;
- channel;
- build date;
- platform;
- architecture;
- runtime version;
- integration protocol version.

---

# 215. GITHUB ENVIRONMENTS

Use:

```text
alpha
beta
release-candidate
production
```

Protect production signing assets.

---

# 216. ACTIONS SECURITY

Use least permissions.

Avoid dangerous:

```text
pull_request_target
```

secret exposure.

Pin/review third-party actions where appropriate.

---

# 217. SECURITY SWEEP

Before promotions, review applicable:

- CodeQL;
- dependency review;
- secret scanning;
- static analysis;
- concurrency safety;
- supply-chain integrity.

---

# 218. DEPENDENCY UPDATE POLICY

Use:

```text
Update
↓
Security/change review
↓
Tests
↓
Alpha
↓
Beta
↓
RC
↓
Stable
```

Do not blindly upgrade.

---

# 219. SUPPLY CHAIN

Release artifacts should include where possible:

- SHA-256;
- SBOM;
- provenance;
- attestation;
- signing.

---

# 220. RELEASE NOTES

Generate from verified:

- code;
- Issues;
- Milestone;
- changes.

Do not assume commit messages alone are truth.

---

# 221. CI MONITORING

After every push:

```text
Push
↓
Monitor
↓
Inspect failure
↓
Fix
↓
Push
↓
Monitor again
```

Push/PR is not completion.

---

# 222. COMPATIBILITY MATRIX

Maintain:

- OS versions;
- CPU architectures;
- provider state;
- runtime versions;
- helper versions;
- integration protocol ranges;
- supported first-party app versions.

---

# 223. UNIT TESTS

Test:

- IDs;
- capability model;
- policies;
- filename handling;
- migrations;
- rate limits;
- retries;
- idempotency;
- route selection;
- verification;
- entitlement logic;
- client scopes;
- integration protocol;
- receipts;
- runtime discovery;
- fallback.

---

# 224. MANUAL END-TO-END TESTS

Test:

- connect Bunkr;
- Finder appearance;
- placeholders;
- download;
- direct save;
- upload;
- rename/delete where supported;
- offline;
- restart;
- reboot;
- service;
- logout/headless transfer;
- first-party app embedded transfer;
- first-party shared-agent transfer;
- host app exits during transfer.

---

# 225. SCALE TESTING

Test:

- 1 file;
- 10 files;
- 10,000 files;
- 100,000 metadata records;
- large files;
- tiny files;
- latency;
- rate limiting;
- extreme requested concurrency.

---

# 226. PERFORMANCE

Use appropriate profiling tools such as Instruments on macOS.

Monitor:

- memory;
- CPU;
- network;
- disk;
- energy;
- thread/concurrency behaviour.

---

# 227. SECURITY DISCLOSURE

Maintain `SECURITY.md` with:

- vulnerability reporting;
- supported versions;
- emergency updates;
- provider kill-switch policy.

---

# 228. PROVIDER LEGAL RESPONSIBILITY

Do not imply:

- permanent storage where provider does not guarantee it;
- guaranteed third-party uptime;
- provider endorsement.

Provider terms remain controlling.

---

# 229. INITIAL SOURCE LAYOUT

Possible:

```text
CloudMapped/
│
├── App/
├── FileProviderExtension/
├── Agent/
├── Service/
├── Runtime/
├── CLI/
├── IntegrationSDK/
│
├── Shared/
│   ├── Models/
│   ├── Endpoint/
│   ├── Providers/
│   ├── Transfer/
│   ├── Sync/
│   ├── Routing/
│   ├── Persistence/
│   ├── Security/
│   ├── Policy/
│   ├── Licensing/
│   ├── Updates/
│   ├── Logging/
│   └── Diagnostics/
│
├── Providers/
│   ├── BunkrProvider/
│   └── MockProvider/
│
├── Executors/
│   ├── Native/
│   └── Rclone/
│
├── Tests/
├── UITests/
├── IntegrationTests/
├── docs/
├── scripts/
├── .github/
├── .claude/
├── .openai/
└── .codex/
```

Adjust intelligently.

---

# 230. INITIAL ARCHITECTURAL TYPES

Establish early:

```text
ProviderCapability
PlatformCapability
UserEntitlement
RemotePolicy
ProviderManifest
ProviderPolicy
Endpoint
EndpointGrant
AccountConnection
CredentialReference
RemoteItem
ContentVersion
MetadataVersion
TransferJob
TransferOperation
TransferExecutor
TransferReceipt
RoutePlanner
ClientApplication
ClientScope
RuntimeCapability
IntegrationProtocolVersion
```

---

# 231. INITIAL MOCK PROVIDER

Before relying entirely on Bunkr, build deterministic MockProvider supporting:

- files;
- folders;
- upload;
- download;
- rename;
- delete;
- quota;
- rate limits;
- latency;
- failures;
- checksums;
- pagination.

---

# 232. INITIAL DOCUMENTATION

Before deep implementation establish:

```text
README.md
LICENSE.md
SECURITY.md
CHANGELOG.md
CONTRIBUTING.md

docs/ARCHITECTURE.md
docs/PROVIDER_SPECIFICATION.md
docs/TRANSFER_MODEL.md
docs/ENDPOINTS.md
docs/INTEGRATION_SDK.md
docs/SERVICE_ARCHITECTURE.md
docs/BUNKR_API.md
docs/FILE_PROVIDER.md
docs/THREAT_MODEL.md
docs/TESTING.md
docs/UPDATES.md
```

---

# 233. RECOMMENDED ROADMAP — FOUNDATION

Foundation should include:

- preserve original project plan;
- GitHub governance;
- branch setup;
- documentation;
- CI/CD;
- security;
- app skeleton;
- Runtime/Core separation;
- provider abstraction;
- endpoint model;
- durable transfer model;
- persistence;
- policy;
- MockProvider;
- integration protocol foundation;
- updater foundations.

---

# 234. ROADMAP — macOS CORE ALPHA

Implement:

- native app;
- File Provider;
- Bunkr auth;
- accounts;
- albums;
- files;
- placeholders;
- download;
- upload;
- direct save.

---

# 235. ROADMAP — RELIABILITY ALPHA

Implement:

- durable queue;
- rate limiting;
- retries;
- concurrency;
- bandwidth;
- schedule;
- verification;
- crash recovery.

---

# 236. ROADMAP — SYNC ALPHA

Implement:

- one-way sync;
- exclusions;
- conflict handling;
- safe delete;
- destructive-change guard;
- plan preview.

---

# 237. ROADMAP — PROVIDERS

Implement/evaluate:

- FTP;
- FTPS;
- SFTP;
- WebDAV;
- S3-compatible;
- rclone backend.

---

# 238. ROADMAP — ROUTING

Implement:

- route planner;
- server-side copy;
- provider-to-provider;
- FXP where safe;
- jobs.

---

# 239. ROADMAP — FIRST-PARTY RUNTIME

Implement:

- machine-readable CLI;
- embedded Runtime API;
- runtime discovery;
- service protocol;
- protocol negotiation;
- capability negotiation;
- client identity;
- scoped permissions;
- transfer receipts;
- shared-agent fallback architecture.

---

# 240. ROADMAP — MEEDYASUITE INTEGRATION

After Runtime API stabilises:

- create/plan MeedyaSuite-core connector;
- integrate representative app;
- verify no full CloudMapped Desktop dependency;
- migrate duplicated provider plumbing safely.

---

# 241. ROADMAP — DEVICE SYNC

Later:

- device identity;
- pairing;
- direct P2P;
- relay;
- service mode.

---

# 242. ROADMAP — ADVANCED SECURITY

Later:

- client-side encryption;
- recovery;
- key rotation;
- Business policy.

---

# 243. BETA

Focus:

- hardening;
- migration tests;
- accessibility;
- updater;
- large-scale tests;
- service reliability;
- embedded/shared runtime compatibility;
- first-party app compatibility.

---

# 244. RELEASE CANDIDATE

Require:

- security sweep;
- independent cross-LLM review;
- signed/notarised package;
- dependency audit;
- runtime compatibility audit;
- documentation audit;
- migration validation;
- CI green.

---

# 245. STABLE

Stable macOS first.

Then:

- Windows;
- Linux;
- mobile companions;

according to roadmap.

---

# 246. AI MODEL ROUTING

User-specified model/platform always takes precedence where available and safe.

Do not hard-code model version numbers permanently.

---

# 247. DEEP PLANNING

Use strongest appropriate reasoning model.

Prefer sequential review:

```text
Agent A findings
↓
Agent B critiques/refines
↓
Agent C refines
↓
Consolidated plan
```

Never parallel deep agents whose findings cannot build on each other.

---

# 248. IMPLEMENTATION MODEL SELECTION

Use economical capable models for straightforward work.

Use stronger models for:

- architecture;
- concurrency;
- File Provider;
- cryptography;
- service privilege;
- migrations;
- security;
- sync reconciliation;
- data integrity.

---

# 249. MANDATORY CROSS-LLM REVIEW

Where both Claude and Codex are available:

```text
Claude implementation
→ Codex independent review
```

or inverse.

Review actual code, not merely summaries.

---

# 250. REVIEW AREAS

Review:

- correctness;
- architecture;
- security;
- privacy;
- concurrency;
- races;
- data integrity;
- filesystem semantics;
- provider handling;
- retries;
- validation;
- credentials;
- tests;
- accessibility;
- performance;
- integration compatibility;
- CI;
- docs.

---

# 251. REVIEW FINDINGS

Do not blindly apply reviewer output.

Validate each finding against actual code.

Then:

- fix valid issue;
- add test;
- re-review where important.

---

# 252. MODEL AVAILABILITY / QUOTA

If a required reviewer is unavailable:

- persist state;
- commit;
- update context;
- update handoff;
- record pending review.

Do not pretend asynchronous work continues when it cannot.

---

# 253. DEFINITION OF DONE

A task is not done because it compiles.

Where relevant, Definition of Done includes:

- implementation;
- requirement verification;
- unit tests;
- integration tests;
- fault tests;
- security review;
- accessibility;
- performance;
- documentation;
- Issues;
- Project;
- Milestone;
- Wiki;
- agent context;
- handoff;
- commit;
- push;
- CI green;
- independent review;
- findings resolved.

---

# 254. NON-NEGOTIABLE DATA SAFETY

When choosing between:

```text
Perfect seamless appearance
```

and:

```text
Preserve user data
```

preserve user data.

Prefer:

- duplicate;
- conflict copy;
- pause;
- warning;
- quarantine;
- reconciliation;

over destructive guessing.

---

# 255. NON-NEGOTIABLE CREDENTIAL SAFETY

Never allow reusable first-party integration to become an excuse for:

- plaintext credential files;
- credentials in CLI args;
- environment-secret sprawl;
- credential duplication;
- unrestricted cross-app access.

---

# 256. NON-NEGOTIABLE FIRST-PARTY UX

A user of MeedyaConverter or another MWBM application should not need to understand CloudMapped's internal architecture.

If an application advertises:

> Upload to SFTP

then installing that application should be sufficient for that functionality.

CloudMapped Desktop is optional.

---

# 257. NON-NEGOTIABLE REUSE RULE

Do not independently implement the same remote-storage plumbing in every MWBM application.

Preferred:

```text
Host Application
↓
CloudMapped SDK / Runtime Contract
↓
CloudMapped Endpoint / Transfer Engine
```

---

# 258. OPEN DECISION GATES

Do not guess final answers to:

## Pricing and plan names

Undecided.

## Exact billing provider

RevenueCat is a strong candidate but abstract it.

## Exact updater implementation

Evaluate current secure framework per platform.

## Encryption format

Requires formal design/security review.

## Linux UI toolkit

Undecided.

## Windows UI framework

Use current native recommendation when implemented.

## rsync bundling

Requires legal/security review.

## Exact public product name for reusable Runtime/SDK

Use working names internally.

Do not invent a permanent marketing name unnecessarily.

## First-party application licensing

Host applications may include CloudMapped functionality without separate consumer licence.

Exact commercial policy undecided.

## Shared service installation mechanism

Design per platform and current OS capabilities.

Do not force a fragile global-runtime mechanism if the platform makes a safer per-app or brokered architecture preferable.

---

# 259. FIRST EXECUTION IN A NEW/EXISTING REPOSITORY

Before implementation:

1. inspect repository;
2. preserve this exact project-plan prompt;
3. inspect branches;
4. inspect Issues;
5. inspect Project;
6. inspect Milestones;
7. inspect Wiki;
8. inspect CI;
9. inspect existing documentation;
10. inspect `.claude/`, `.openai/`, `.codex/`;
11. establish single working branch;
12. reconcile existing work with this plan;
13. establish architecture/docs;
14. establish CI/security;
15. establish MockProvider;
16. establish Runtime/Core boundaries;
17. establish integration abstractions;
18. only then begin deep Bunkr-specific implementation.

---

# 260. GIRFT PROCESS

For every significant subsystem:

```text
Research
↓
Understand platform/provider constraints
↓
Inspect existing mature components
↓
Review licence/security
↓
Define architecture
↓
Define failure/data-safety semantics
↓
Define tests
↓
Implement
↓
Test
↓
Security review
↓
Independent review
↓
Document
↓
Integrate
```

---

# 261. FINAL PRODUCT EXPECTATION

CloudMapped Desktop should feel like a polished native storage application.

A user should experience:

- native filesystem integration;
- clean UI;
- simple setup;
- understandable progress;
- reliable transfer;
- background operation;
- secure credentials;
- safe sync;
- powerful Expert configuration if desired.

At the same time, another MWBM application should be able to request:

> **Securely ship this file to this remote destination and tell me when it has been verified.**

without implementing:

- FTP;
- FTPS;
- SFTP;
- WebDAV;
- S3;
- Bunkr;
- rate limiting;
- retries;
- routing;
- rclone;
- checksums;
- background transfer;
- credential plumbing;

for itself.

---

# 262. FINAL ARCHITECTURAL SUMMARY

The intended model is:

```text
                        CLOUDMAPPED PLATFORM
                                │
                ┌───────────────┼────────────────┐
                │               │                │
              Core           Runtime        Integration API
                │               │                │
        ┌───────┴──────┐        │                │
        │              │        │                │
Providers        Transfer/Sync  │                │
Routing          Verification   │                │
Policy           Security       │                │
        │              │        │                │
        └──────────────┴────────┴────────────────┘
                                │
             ┌──────────────────┼─────────────────────┐
             │                  │                     │
     CloudMapped Desktop   MeedyaConverter      MeedyaManager
             │                  │                     │
             │                  └─────────┬───────────┘
             │                            │
             │                     MeedyaSuite-core
             │                    integration connector
             │
             └──────────────┬─────────────────────────┐
                            │                         │
                 Optional Shared Agent       Bundled Runtime
                            │                         │
                            └─────────┬───────────────┘
                                      │
                               Remote Storage
```

---

# 263. FINAL STANDING DIRECTIVE

Continuously reconcile:

```text
Original User Project Plan
            ↓
Current Authoritative Project Plan
            ⇅
Actual Code and Tests
            ⇅
GitHub Issues
            ⇅
GitHub Project
            ⇅
GitHub Milestones
            ⇅
GitHub Wiki
            ⇅
Repository Documentation
            ⇅
Claude / Codex Context
            ⇅
Handoff
```

The original prompt remains preserved.

The living project plan evolves transparently.

Actual code and tests remain the evidence of what really exists.

Above all:

> **Protect user data.**

> **Protect credentials and encryption keys.**

> **Build native software properly.**

> **Reuse mature infrastructure where appropriate.**

> **Do not duplicate provider plumbing across MWBM products.**

> **Do not require the full CloudMapped Desktop application for other first-party apps to use CloudMapped-powered functionality.**

> **Let host applications bundle the minimum compatible CloudMapped Runtime required to fulfil their own advertised functionality.**

> **Use a compatible shared CloudMapped Agent/Service opportunistically where it improves background execution and efficiency.**

> **Keep CloudMapped in control of storage orchestration, provider policy, transfer safety and security.**

> **Build incrementally while deliberately supporting the larger long-term platform.**

> **GIRFT.**