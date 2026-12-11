# Recall — [H-09] Cross msg recipient can block checkpoint submission

> **Vulnerability classes:** severity/high · platform/code4rena · sector/staking · sector/governance
>
> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork, no RPC.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65096-h-09-cross-msg-recipient-can-block-checkpoint-submission-cod.md -->
<!-- date: 2025-02 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/poc` · `severity/high` · protocol Recall

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Unbounded returndata from IPC recipient gas-bombs checkpoint execution under remaining gas |
| **Protocol** | [Recall](https://code4rena.com/reports/2025-02-recall) (IPC / subnet actor) |
| **Finding** | Code4rena 2025-02-recall · #65096 |
| **Report** | [2025-02-recall](https://code4rena.com/reports/2025-02-recall) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/65096-h-09-cross-msg-recipient-can-block-checkpoint-submission-cod.md) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

Unbounded returndata from IPC recipient gas-bombs checkpoint execution under remaining gas

---

## The vulnerable code

```solidity
return target.call{value: value}(data); // @> VULN: unbounded returndata copy
```

**Fix:** Use ExcessivelySafeCall with a small maxCopy (e.g. 256 bytes).

---

## Root cause

See vulnerable line above. Reduced synthetic preserves the blamed statement verbatim (`@> VULN`).

---

## Preconditions

- Audited Recall / IPC contracts at contest commit `ab5f90b9`.
- Attack path as described in the Code4rena report.

---

## Attack walkthrough

1. Deploy the synthetic vulnerable surface.
2. Execute the attack in `Exploit.run()`.
3. Assert the report's concrete harm (funds / liveness / forged consensus).

---

## Diagrams

```mermaid
flowchart TD
    A["Attacker crafts inputs"] --> B["Vulnerable function executes"]
    B --> C{"Bug condition?"}
    C -- "yes" --> D["HARM: Unbounded returndata from IPC recipient gas-bombs checkpoint execution under remaining gas"]
    C -- "no" --> E["Would be safe if fixed"]
```

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as Vulnerable
    participant S as State
    A->>V: trigger
    V->>S: bad update
    Note over V: @> VULN line
    S-->>A: harm realized
```

## Remediation

Use ExcessivelySafeCall with a small maxCopy (e.g. 256 bytes).

---

## Fix

**Call IPC recipients through ExcessivelySafeCall and copy at most 128 bytes of returndata.**
`functionCallWithValue` now calls the recipient with
`ExcessivelySafeCall.excessivelySafeCall(target, gasleft(), value, MAX_MEMORY_SIZE, data)`. The
call still forwards all remaining gas and still returns `(success, returndata)`, but at most
`MAX_MEMORY_SIZE` (128) bytes of returndata are copied into the executor's memory. The library
function and the constant are added at the end of the file; nothing else changes (storage layout,
interface, the `Exploit` and the recipients are as before). This is the fix IPC shipped in
[consensus-shipyard/ipc#1343](https://github.com/consensus-shipyard/ipc/commit/b9eaf9c25249ac51445a9b969fd15be0881c84c5).

```diff
             revert("InvalidSubnetActor");
         }
 
-        // FIX: use ExcessivelySafeCall with a small maxCopy (e.g. 256 bytes)
-        return target.call{value: value}(data); // @> VULN: low-level call copies unbounded returndata into memory — recipient can gas-bomb the checkpoint
+        // FIX: ExcessivelySafeCall copies at most MAX_MEMORY_SIZE (128) bytes of returndata; gas is still forwarded in full
+        return ExcessivelySafeCall.excessivelySafeCall(target, gasleft(), value, MAX_MEMORY_SIZE, data);
     }
```

```diff
+/// @dev FIX: returndata cap, as in the IPC fix (consensus-shipyard/ipc#1343, AssetHelper.MAX_MEMORY_SIZE).
+uint16 constant MAX_MEMORY_SIZE = 128;
+
+/// @dev FIX: nomad-xyz/ExcessivelySafeCall's excessivelySafeCall, the library the IPC fix imports (verbatim).
+library ExcessivelySafeCall {
+    function excessivelySafeCall(
+        address _target,
+        uint256 _gas,
+        uint256 _value,
+        uint16 _maxCopy,
+        bytes memory _calldata
+    ) internal returns (bool, bytes memory) {
+        // set up for assembly call
+        uint256 _toCopy;
+        bool _success;
+        bytes memory _returnData = new bytes(_maxCopy);
+        // dispatch message to recipient
+        // by assembly calling "handle" function
+        // we call via assembly to avoid memcopying a very large returndata
+        // returned by a malicious contract
+        assembly {
+            _success := call(
+                _gas, // gas
+                _target, // recipient
+                _value, // ether value
+                add(_calldata, 0x20), // inloc
+                mload(_calldata), // inlen
+                0, // outloc
+                0 // outlen
+            )
+            // limit our copy to 256 bytes
+            _toCopy := returndatasize()
+            if gt(_toCopy, _maxCopy) {
+                _toCopy := _maxCopy
+            }
+            // Store the length of the copied bytes
+            mstore(_returnData, _toCopy)
+            // copy the bytes from returndata[0:_toCopy]
+            returndatacopy(add(_returnData, 0x20), 0, _toCopy)
+        }
+        return (_success, _returnData);
+    }
+}
```

**Why it stops the exploit.** The gas bomb's `handleIpcMessage` returns 48 KiB and itself uses
40,122 gas, which fits the 60k stipend. On the original code `target.call` then copies all 48 KiB
into the executor's memory, and the executor runs out of gas before it can record the result
(the trace shows `EvmError: ReentrancySentryOOG` in `executeCrossMsg`), so
`submitCheckpointAndExecute` reverts with `checkpoint submission blocked`. With the fix the
returndata stays in the return buffer and only 128 bytes are copied: the bomb message completes in
46,127 gas, `executed` goes from 1 to 2 and the checkpoint is applied. The PoC's own harm check
`require(blocked, ...)` then reverts with `checkpoint must be blocked by gas bomb`, rolling the run
back. A recipient can still burn gas inside its own call, but that only fails its own call; the
real gateway catches a failed recipient call (the reason `LibGateway.executeCrossMsg` uses a
low-level call, per its natspec), whereas this reduced model reverts the batch on any failed
message. What the fix removes is the recipient's ability to run the caller out of gas.

**Provenance.** The Code4rena report lists H-09 as disputed by Recall and records no fix. Recall's
contracts are IPC's, and IPC shipped the auditor's recommendation (use
[ExcessivelySafeCall](https://github.com/nomad-xyz/ExcessivelySafeCall)) in PR #1343, commit
[b9eaf9c](https://github.com/consensus-shipyard/ipc/commit/b9eaf9c25249ac51445a9b969fd15be0881c84c5)
("fix: add ExcessivelySafeCall"): `AssetHelper.functionCallWithValue` and `ierc20Transfer` call
through `excessivelySafeCall(gasleft(), value, MAX_MEMORY_SIZE, data)` with
`MAX_MEMORY_SIZE = 128`. The patch applies the `functionCallWithValue` part, the call this PoC
models. The synthetic has no dependencies, so the library function is copied into the file
(its unused `LOW_28_MASK` constant and other functions are left out). The PoC's own comment and the
Remediation above suggest a 256-byte cap; the patch uses IPC's 128.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65096-h-09-cross-msg-recipient-can-block-checkpoint-submission-cod.sol](patch/src/test/65096-h-09-cross-msg-recipient-can-block-checkpoint-submission-cod.sol);
[test/65096-h-09-cross-msg-recipient-can-block-checkpoint-submission-cod_patch.sol](test/65096-h-09-cross-msg-recipient-can-block-checkpoint-submission-cod_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the bomb batch reverts under the 60k stipend, `executed` stays 1 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `checkpoint must be blocked by gas bomb`; replaying the batches, the bomb message executes (`executed` = 2, `lastRetLength` = 128) |
| `test_patched_checkpointBatchStillExecutes` (functionality) | PASS: an honest call returns its full 96-byte result (`hex"01"`); a batch honest, bomb, honest executes in full under 60k; a recipient without code still reverts with `InvalidSubnetActor` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed executor. "Go to the fix" stops on the `excessivelySafeCall` that
calls the gas-bomb recipient.

---

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/65096-h-09-cross-msg-recipient-can-block-checkpoint-submission-cod.md)
- [Code4rena report 2025-02-recall](https://code4rena.com/reports/2025-02-recall)
- Reduced source: [code-423n4/2025-02-recall@ab5f90b9](https://github.com/code-423n4/2025-02-recall/tree/ab5f90b9b0322016ecce6dd71c528a935544bec5)
