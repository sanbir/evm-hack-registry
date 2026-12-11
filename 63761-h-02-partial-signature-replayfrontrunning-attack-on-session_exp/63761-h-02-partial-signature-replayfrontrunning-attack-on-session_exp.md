# Sequence — partial session-signature replay / frontrun (H-02)

> **Vulnerability classes:** vuln/signature/partial-replay · vuln/mev/frontrun · vuln/bridge/replay · vuln/atomicity

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/63761-h-02-partial-signature-replayfrontrunning-attack-on-session_exp.sol](test/63761-h-02-partial-signature-replayfrontrunning-attack-on-session_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63761-h-02-partial-signature-replayfrontrunning-attack-on-session.md -->
<!-- date: 2025-10 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `sector/account` · `sector/dex` · `sector/staking` · genome: `replay` · `griefing` · `frontrun` · `permit-fork-replay` · `fot-slippage`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — multi-call session that reverts on a later `BEHAVIOR_REVERT_ON_ERROR` leaves per-call signatures reusable; attacker executes a prefix of the payload alone and steals funds / breaks atomicity |
| **Protocol** | [Sequence](https://code4rena.com/reports/2025-10-sequence) — `Calls.sol` + `SessionSig.sol` |
| **Vulnerable code** | Nonce bumped before execution (undone on full revert) + per-call `hashCallWithReplayProtection` not bound to full payload |
| **Bug class** | Partial signature replay / mempool frontrun of multi-call sessions |
| **Finding** | Code4rena — Sequence 2025-10 · H-02 · reporter **montecristo** |
| **Report** | [2025-10-sequence](https://code4rena.com/reports/2025-10-sequence) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/63761-h-02-partial-signature-replayfrontrunning-attack-on-session.md) |
| **Status** | Audit finding. Local synthetic reduction of the session execute + per-call sig path. |
| **Compiler** | `^0.8.24` (PoC) |
| **Repo@commit** | [code-423n4/2025-10-sequence@b0e5fb15](https://github.com/code-423n4/2025-10-sequence/tree/b0e5fb15bf6735ec9aaba02f5eca28a7882d815d) |

---

## TL;DR

1. `Calls.execute` bumps the nonce, validates the session signature, then runs calls.
2. A later call with `BEHAVIOR_REVERT_ON_ERROR` reverts the **entire** transaction → nonce not consumed.
3. Session sigs are recovered **per call index**, not over the full payload.
4. Attacker trims `[A,B]` + `[SigA,SigB]` down to `[A]` + `[SigA]` and re-submits.
5. HARM: Call A alone transfers 100 WETH from the wallet to the attacker.

---

## The vulnerable code

```solidity
nonce = usedNonce + 1; // @> VULN: undone if a later call reverts the tx
// ...
revert Reverted(i); // full revert → nonce unconsumed
// ...
return keccak256(abi.encodePacked(DOMAIN, space, nonce, callIdx, ...)); // @> VULN: per-call only
```

**Fix:** bind each session call signature to the complete payload hash.

---

## Root cause

Atomic multi-call semantics are enforced only by full-tx revert, but authorization is per-call. When the revert also rolls back nonce consumption, every proper prefix of a signed multi-call remains a valid standalone payload.

---

## Preconditions

- A multi-call session payload with per-call session signatures.
- At least one later call uses `BEHAVIOR_REVERT_ON_ERROR` and fails (or attacker frontruns a subset from the mempool).

---

## Attack walkthrough

1. Session signs `[transfer tokens to attacker, alwaysRevert]` both with REVERT_ON_ERROR.
2. Full execute reverts on call 1; nonce stays 0; wallet still funded.
3. Attacker submits only call 0 + Sig0.
4. Transfer succeeds; wallet drained.

---

## Diagrams

```mermaid
sequenceDiagram
    participant S as Session signer
    participant W as SessionWallet
    participant A as Attacker

    S->>W: execute A then B REVERT_ON_ERROR
    W-->>W: B reverts whole tx nonce unconsumed
    A->>W: execute only A with SigA
    W->>A: transfer wallet tokens
```

---

## Impact

Financial loss (partial execution of transfers/swaps), state corruption (broken atomicity), and mempool frontrun grief of legitimate multi-call sessions.

---

## Fix

**Sign each session call over the full payload hash and its index.** The wallet now checks each
session signature against `keccak256(payloadHash, callIdx)`, where `payloadHash` covers every call
of the batch (plus domain, space and nonce), instead of a digest of that one call. This is the fix
Sequence shipped in [wallet-contracts-v3 PR #89](https://github.com/0xsequence/wallet-contracts-v3/pull/89)
(`hashCallWithReplayProtection` became `hashPayloadCallIdx`). Nonce handling, the storage layout
and `execute` are unchanged.

```diff
-            bytes32 callHash = hashCallWithReplayProtection(space, usedNonce, i, calls[i]);
+            bytes32 callHash = hashPayloadCallIdx(space, usedNonce, i, calls); // FIX: sign over the whole batch
```

```diff
-    function hashCallWithReplayProtection(
+    function hashPayloadCallIdx(
         uint256 space_,
         uint256 nonce_,
         uint256 callIdx,
-        Call calldata call
+        Call[] calldata calls
     ) public pure returns (bytes32 callHash) {
-        // FIX: include keccak256(abi.encode(allCalls)) / full payload hash in the digest
-        // @> VULN: only this call's body is hashed — not the full payload — enables partial replay
-        return keccak256(abi.encodePacked(DOMAIN, space_, nonce_, callIdx, call.value, keccak256(call.data), call.behaviorOnError)); // @> VULN: per-call only
+        // FIX: the digest commits to every call of the batch, so a signature only verifies inside that exact batch
+        bytes32 payloadHash = keccak256(abi.encode(DOMAIN, space_, nonce_, hashCalls(calls)));
+        return keccak256(abi.encodePacked(payloadHash, callIdx)); // FIX: keccak256(payloadHash, callIdx)
     }
```

```diff
+/// @dev FIX helper: hash of every call in a session batch (`to` omitted, as in the
+///      reduction's per-call digest), the stand-in for Payload.hashFor's call list.
+function hashCalls(SessionWallet.Call[] calldata calls) pure returns (bytes32) {
+    bytes32[] memory h = new bytes32[](calls.length);
+    for (uint256 i = 0; i < calls.length; i++) {
+        h[i] = keccak256(abi.encode(calls[i].value, keccak256(calls[i].data), calls[i].behaviorOnError));
+    }
+    return keccak256(abi.encodePacked(h));
+}
```

The patched copy of the PoC also replaces the `Exploit`'s six precomputed signature constants
(`R0`…`V1`) with the session signer's signatures for the same `[A, B]` batch under the new scheme
(same key, same calls). The attack itself is unchanged.

**Why it stops the exploit.** The attack resubmits call A with SigA as the one-call batch `[A]`.
Under the fix, call 0 of `[A]` has a different digest from call 0 of `[A, B]`, because
`payloadHash` now includes call B. SigA no longer recovers the session signer, so `execute`
reverts with `InvalidSignature` and `run()` reverts with it. The signed batch `[A, B]` still
verifies and still reverts on call B, leaving the nonce at 0. That is harmless now: the batch can
only ever execute in full. The attacker gets 0 WETH and the wallet keeps its 100 WETH (vulnerable
run: 100 WETH stolen).

**Provenance.** Code4rena's recommendation was to bind session call signatures to the complete
payload hash. Sequence's [audit response](https://github.com/0xsequence/wallet-contracts-v3/blob/master/audits/code4rena-audit-response.md)
records H-02 as fixed in PR #89, which signs `keccak256(Payload.hashFor(payload, wallet), callIdx)`
(and also fixes M-01, cross-wallet replay). The patch applies that change to this reduction. As in
the PoC's original per-call digest, the reduction's payload hash leaves out each call's `to` and
the wallet address, so the precomputed signatures do not depend on CREATE addresses. The real
`hashFor` covers both.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63761-h-02-partial-signature-replayfrontrunning-attack-on-session.sol](patch/src/test/63761-h-02-partial-signature-replayfrontrunning-attack-on-session.sol);
[test/63761-h-02-partial-signature-replayfrontrunning-attack-on-session_patch.sol](test/63761-h-02-partial-signature-replayfrontrunning-attack-on-session_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the trimmed `[A]` replay moves 100 WETH to the attacker; wallet drained; nonce 1 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `InvalidSignature`; attacker 0 WETH, wallet keeps 100 WETH, nonce 0 |
| `test_patched_fullBatchSigsVerifyOnlyAsWholeBatch` | PASS: the `[A, B]` signatures pass validation and the batch fails only with `Reverted(1)`; trimmed to `[A]`, SigA is rejected |
| `test_patched_signedBatchExecutes` | PASS: a signed two-call batch pays 40 and 60 WETH and consumes the nonce; replaying it fails; a signed one-call batch then works |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed wallet. "Go to the fix" stops where the wallet hashes the trimmed
`[A]` batch into a digest the session signer never signed.

---

## Sources

- [AuditVault finding #63761](https://github.com/Auditware/AuditVault/blob/main/findings/63761-h-02-partial-signature-replayfrontrunning-attack-on-session.md)
- [Code4rena 2025-10-sequence](https://code4rena.com/reports/2025-10-sequence)
- Source: [code-423n4/2025-10-sequence@b0e5fb15](https://github.com/code-423n4/2025-10-sequence/blob/b0e5fb15bf6735ec9aaba02f5eca28a7882d815d/src/modules/Calls.sol)
