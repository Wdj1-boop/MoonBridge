# MoonBridge P0 data model and transaction contract

Status: frozen executable-contract companion for P0. This document describes the model implemented by the MoonBit kernel and in-memory `StorePort` test adapter. It is **not** evidence of a production Postgres schema, migration, durability, or multi-process isolation.

## 1. Entities and invariants

### Operation

| field | type | invariant |
|---|---|---|
| `operationId` | opaque string | unique primary key |
| `tenant`, `userId`, `sessionId`, `agentId`, `taskId` | strings | copied only from verified server-side identity; never from client `context` |
| `capability`, `contractVersion`, `policyVersion`, `adapterVersion` | strings | fixed when prepared |
| `risk`, `requiredScope` | enum/string | must equal the registered capability contract at preparation and commit |
| `paramsHash` | digest string | JCS + configured normalizer + injected Hasher over schema/permission-checked params |
| `diffHash`, `normalizedDiffJson` | digest/JSON | server/trusted-Adapter dry-run diff; never agent-described |
| `dryRunId`, `baseVersion`, `paramsJson` | strings/integer/JSON | bound dry-run identity, upstream optimistic-lock version, canonical parameters |
| `state` | enum of 15 states | transitions restricted by `operation-states.json`; `UNKNOWN` is not failure; `MANUAL_REVIEW` is not terminal |
| `version` | non-negative integer | store-managed optimistic state version; starts at 0 and increments on accepted state updates |
| `fenceToken` | non-negative integer | starts at 0; increments on commit authorization and again on recovery-lease acquisition; stale values are rejected |
| `approvalId` | optional string | required for R2/R3; at most one bound approval |
| `quotaReservationId` | optional string | at most one live reservation per operation |
| `resumeState` (`cancel_resume`) | optional enum | stored while `state=CANCEL_REQUESTED`; pre-side-effect resumes may cancel, in-flight resumes return to tracking |
| `originalWriteObserved` | boolean | true when an upstream write/partial write was observed; **never cleared by COMPENSATED** |
| `upstreamRecordId`, `resultJson`, `failureCode`, `manualReviewReason` | optional | sanitized association/outcome/disposition; never raw upstream stacks/SQL/secrets |
| `recoveryAttempts` | integer | count of reconcile observations recorded |
| `createdAtMs`, `updatedAtMs` | epoch ms | produced by injected clock; tests use a fixed fake clock |
| `deadlineMs` | epoch ms | commit fails once `nowMs >= deadlineMs` |

P0 in-memory indexes/scans enforce: `operationId` unique; `dryRunId` unique; approval id unique and one approval per operation; one quota reservation per operation; one lease per operation; idempotency unique key described below; and `(tenant, upstreamRecordId)` uniqueness when an upstream id is present. Production Postgres must enforce the same constraints in real migrations.

### Approval

`ApprovalBinding` contains all fields required by design section 5.4:

`{approvalId, operationId, dryRunId, paramsHash, diffHash, baseVersion, policyVersion, contractVersion, adapterVersion, tenant, userId, agentId, taskId, risk, userAuthEpoch, agentAuthEpoch, approvers[], endUserConfirmed, expiresAtMs}`.

| field | type | invariant |
|---|---|---|
| `approvalId` | string | unique primary key |
| binding fields above | exact values | every field must equal the authoritative operation and current server versions; any change returns `APPROVAL_MISMATCH` |
| `approvers` | string array | requester excluded, entries non-empty and distinct; R2 requires >=1, R3 requires >=2 plus `endUserConfirmed=true` |
| `expiresAtMs` | epoch ms | `expiresAtMs > nowMs` at approval storage and commit |
| `used`, `consumedAtMs` | boolean/optional ms | single-use marker set inside the commit transaction; a consumed approval is rejected on reuse |

Unique constraints: `approvalId` primary key; at most one unconsumed approval per `(operationId, dryRunId)`.

### Idempotency

Key: `(tenant, agentId, capability, idempotencyKey)`.

| field | type | invariant |
|---|---|---|
| key components | strings | unique composite primary key |
| `operationId` | string | stable operation identity returned for a matching replay/in-flight duplicate |
| `userId`, `sessionId`, `taskId` | strings | full delegation binding |
| `paramsHash`, `contractVersion`, `policyVersion` | strings | request binding |
| `state` | `Reserved | Completed | Abandoned` | `Reserved` survives timeout/UNKNOWN; no silent delete/replacement |
| `responseJson` | optional string | completed replay reference; response is re-projected through current `readableFields`/masking |
| `expiresAtMs` | epoch ms | at least 7 days after creation in P0 (`createdAtMs + 604800000`) |
| `createdAtMs`, `updatedAtMs` | epoch ms | injected clock |

Conflict rule: same key with any different bound field returns `IDEMPOTENCY_CONFLICT` and never overwrites the row. Same bound request returns the same `operationId`; duplicate dry-run does not invoke the Adapter again.

### Quota reservation

Key: `(tenant, agentId, capability, reservationId)`; unique `operationId`; aggregate buckets: UTC day and minute from the injected clock.

| field | type | invariant |
|---|---|---|
| `reservationId`, `operationId` | strings | unique reservation / one live reservation per operation |
| `tenant`, `agentId`, `capability` | strings | quota bucket |
| `windowDay`, `windowMinute` | integers | `nowMs / 86400000`, `nowMs / 60000` |
| `rows` | integer | `1 <= rows <= capability.quotas.maxRows`; live minute count `< capability.quotas.rpm` |
| `amountMinor` | integer | non-negative; same-day `Reserved` amount plus request `<= dailyAmountMinor` |
| `state` | `QuotaReserved | Settled | Released` | `QuotaReserved` and `Settled` consume capacity; only `Released` frees it; transition is idempotent per operation |
| `createdAtMs`, `updatedAtMs` | epoch ms | injected clock |

A failed capacity check leaves no partial reservation.

### Recovery lease, outbox, audit and manual queue

- `LeaseRecord{operationId, workerId, fenceToken, expiresAtMs}`: one per operation; short TTL capped at 300000 ms in P0; acquisition fails if an unexpired lease exists; acquisition increments `Operation.fenceToken`. The lease fence is for query/reconcile, not for Adapter commit.
- `OutboxEvent{eventId, operationId, sequence, eventType, payloadJson, createdAtMs, published}`: sequence is strictly increasing per operation; commit start, observed outcome, unknown, cancel and compensation events are appended with state changes. `EventInbox` consumer deduplicates eventId and buffers out-of-order sequence numbers, applying only in ascending order.
- `AuditEntry{seq, eventId, operationId, eventType, occurredAtMs, actor, payloadJson, prevHash, entryHash}`: append-only global sequence with `prevHash` chain and periodic signed `AuditCheckpoint{seq, entryHash, signature}`. Audit unavailable causes R2/R3 commit fail-close; `COMMIT_STARTED` records permission to dispatch, `COMMIT_OBSERVED` records an observed result.
- `ManualSettlementItem{operationId, reason, createdAtMs, resolved}`: compensation failure inserts one unresolved item; resolving does not erase `originalWriteObserved` or history.

## 2. Transaction boundaries

`StorePort.commit_transaction(CommitTxnRequest)` is the single atomic write primitive for dispatch authorization. In P0 the in-memory store executes all validation before one mutation section and cannot yield between them; production must map this exact contract to one serializable database transaction / conditional-write unit.

Inside the transaction:

1. operation exists, binding fields match the request, state is `APPROVED`, dry-run/deadline have not expired, and `request.expectedVersion == operation.baseVersion` (the upstream optimistic-lock version returned by dry-run; `Operation.version` is store-managed and not client-supplied);
2. trusted identity/token audience, expiry, jti replay, live user/session/agent/task epochs, current policy version and four-way scope intersection are rechecked; any kill switch blocks new writes;
3. risk matches the capability contract; for R2/R3 the complete approval binding matches, approval is unused/unexpired, separation/dual-control rules pass;
4. request `rows` and `amountMinor` match the stored parameters and quota capacity (rows, daily amount, rpm) is available;
5. idempotency key is bound to the same operation/delegation/params/contract/policy or a conflict aborts; a new `Reserved` row is created when absent;
6. audit availability is a precondition and `COMMIT_STARTED` is appended before returning; if append fails, no state/quota/idempotency/approval/jti/fence mutation survives;
7. `fenceToken = old + 1`, `version = old + 1`, state becomes `COMMITTING`, quota becomes `QuotaReserved`, approval becomes used, jti is consumed, and a transactional outbox event is inserted;
8. the Adapter is called only after the transaction returns the new fence.

Repeated commit for an already-fenced operation with the same binding returns `Existing(operationId, state)` without incrementing the fence or dispatching a second write. A different binding is rejected with `PRECONDITION_FAILED`, `AUTHZ_DENIED`, `APPROVAL_MISMATCH`, or `IDEMPOTENCY_CONFLICT` as applicable.

## 3. Fencing, timeout and recovery algorithm

```text
commit_transaction(req):
  validate binding, APPROVED state, dry-run/deadline, auth, approval, quota, audit
  nextFence = operation.fenceToken + 1
  append COMMIT_STARTED audit; persist fence/version/state=COMMITTING/quota/idem/approval-consumed/outbox atomically
  return receipt{operationId, fenceToken=nextFence, baseVersion}

adapter_authorized(operationId, F):
  operation.state == COMMITTING
  && operation.fenceToken == F
  && no recovery lease has lease.fenceToken == F
  && operation is not in a recovery-lease query-only state

acquire_recovery_lease(op, worker, ttl):
  state in {PREPARING, APPROVED, COMMITTING, UNKNOWN}
  no other unexpired lease
  nextFence = op.fenceToken + 1
  append recovery lease audit
  op.fenceToken = nextFence; store lease{worker, nextFence, now+ttl}

reconcile(worker, leaseFence, observation):
  require lease.worker == worker && lease.fenceToken == leaseFence
  && op.fenceToken == leaseFence && now <= lease.expiresAtMs
  && op.state in {COMMITTING, UNKNOWN}
  append COMMIT_OBSERVED (when observed) and RECONCILIATION evidence, then classify
```

- Any delayed invocation with an older fence is rejected with `PRECONDITION_FAILED` and reaches zero upstream mutation.
- The lease holder can only query/reconcile; `validate_adapter_commit` rejects the lease fence itself. Authorizing any fresh dispatch requires a new commit transaction that increments the fence again.
- Timeout, connection reset, unavailable transport or malformed/unknown commit reply enters `UNKNOWN`; it never auto-retries commit and never directly starts compensation. Quota and idempotency reservations stay held.
- Reconciliation observations: `APPLIED -> SUCCEEDED`, `FAILED -> FAILED`, `NOT_EXECUTED -> FAILED` with `originalWriteObserved=false` and quota released, `STILL_UNKNOWN -> UNKNOWN` (lease retained until expiry), `MANUAL_REVIEW -> MANUAL_REVIEW` plus unresolved manual item.
- If audit becomes unavailable after dispatch, `record_commit_result` fails closed with `AUDIT_UNAVAILABLE`, keeps the operation in `UNKNOWN`, records the pending observation/result internally, and returns no success claim. After audit recovery, reconciliation appends time-accurate `COMMIT_OBSERVED`/`RECONCILIATION` entries and resolves the state; it never backdates or invents a missing event.

## 4. Cancel and compensation boundaries

- `CANCEL_REQUESTED` stores `resumeState`. A pre-side-effect state (`INIT/PREPARING/PREPARED/APPROVAL_PENDING/APPROVED`) may transition to `CANCELLED`. `COMMITTING/UNKNOWN/MANUAL_REVIEW` save the original state as resume state and return `MustResumeTracking`; `resume_cancelled_tracking` restores that state. Cancellation never marks an already-dispatched or unknown write as unexecuted.
- Only `FAILED` with `originalWriteObserved=true` and a declared compensating capability may enter `COMPENSATING`. `UNKNOWN` and `SUCCEEDED` cannot be blindly compensated.
- `finish_compensation(false, reason)` transitions to `COMPENSATION_FAILED`, appends the failure audit/outbox and inserts an unresolved manual-settlement item; quota remains reserved and the API returns `COMPENSATION_FAILED`. The operation is never reported as rolled back.
- `COMPENSATED` is a terminal disposition while `originalWriteObserved` remains true. `MANUAL_REVIEW` is non-terminal until disposition.

## 5. P0 storage boundary

The in-memory `StorePort` adapter is deterministic, single-process, and intended for tests and port-level vertical slicing. It supplies deterministic ID/clock/hash/signature doubles, SpyHttpAdapter fault injection and spies. It does **not** provide durability, multi-process serializability, backups, point-in-time recovery, migrations, WORM storage, KMS-backed signatures, or production network I/O. Those require separate implementations and independent evidence as listed in `STATUS.md`.
