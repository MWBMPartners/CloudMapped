# Architecture Decision Records

Numbered records of significant CloudMapped decisions, required by §189.

The convention itself — numbering, statuses, and the rule that ADRs are
**superseded rather than rewritten or deleted** — is defined in
[ADR-0001](0001-record-architecture-decisions-in-adrs.md). Read that first.

`PROJECT.md ## Decision log` is the index of *what* was decided. These files
record *why*, and what each decision costs.

## Index

| ADR | Decision | ID | Status |
|---|---|---|---|
| [0001](0001-record-architecture-decisions-in-adrs.md) | Record architecture decisions in ADRs | D-008 | Accepted |
| [0002](0002-proprietary-licence-with-sdk-licence-deferred.md) | Proprietary licence, with the Runtime/SDK licence deferred | D-001 | Accepted |
| [0003](0003-protect-main-and-release-candidate-only.md) | Protect `main` and `release-candidate`, leave `alpha` and `beta` writable | D-002 | Accepted |
| [0004](0004-integration-sdk-lives-in-cloudmapped.md) | The Integration SDK lives in CloudMapped, not in MeedyaSuite-core | D-003 | Accepted |
| [0005](0005-protocol-first-endpoint-model-with-oauth-account-layer.md) | Protocol-first endpoint model with an OAuth account layer | D-004 | Accepted |
| [0006](0006-generate-the-xcode-project-with-xcodegen.md) | Generate the Xcode project with XcodeGen | D-005 | Accepted |
| [0007](0007-macos-15-deployment-floor.md) | macOS 15 deployment floor, Liquid Glass behind availability checks | D-006 | Accepted |
| [0008](0008-subprocess-boundary-and-sandboxing.md) | Sandboxed File Provider extension; subprocesses only in the Transfer Service | D-007 | Accepted |
| [0009](0009-file-provider-not-fuse.md) | Use the replicated File Provider extension, not FUSE | — | Accepted |
| [0010](0010-rclone-as-an-execution-backend-under-cloudmapped-orchestration.md) | rclone is an execution backend, never the architecture | — | Accepted |
| [0011](0011-encryption-is-a-pipeline-transform.md) | Client-side encryption is a pipeline transform, not a provider variant | — | Accepted |
| [0012](0012-remote-policy-is-untrusted-input.md) | Remote policy is untrusted input and can never issue commands | — | Accepted |
| [0013](0013-runtime-core-separation.md) | CloudMapped Desktop is one consumer of the runtime, not the runtime | — | Accepted |
| [0014](0014-s3-and-sftp-before-bunkr.md) | S3 and SFTP ship before Bunkr | D-009 | Accepted |
| [0015](0015-bounded-memory-payload-contract.md) | Payloads stream in bounded chunks; the manifest advertises only what is callable | D-010 | Accepted |

<!-- Never remove a row: a superseded ADR keeps its row, with its status updated
     and a link to the ADR that replaced it. -->

| [0014](0014-track-native-xcode-project.md) | Track the native Xcode project | D-013 | Accepted |
