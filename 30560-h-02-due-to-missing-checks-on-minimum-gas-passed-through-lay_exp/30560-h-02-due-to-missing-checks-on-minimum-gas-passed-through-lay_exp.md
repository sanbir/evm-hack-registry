# Decent — Missing min-gas checks permanently block the LayerZero channel

> **Vulnerability classes:** vuln/dos/unbounded-loop · impact/dos · genome/unbounded-loop · dos-resistance

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/30560-h-02-due-to-missing-checks-on-minimum-gas-passed-through-lay_exp.sol](test/30560-h-02-due-to-missing-checks-on-minimum-gas-passed-through-lay_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/30560-h-02-due-to-missing-checks-on-minimum-gas-passed-through-lay.md -->
<!-- date: 2024-01 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `sector/bridge` · `vuln/dos/unbounded-loop` · `novelty/known-pattern` · genome: `unbounded-loop` · `known-pattern` · `permanent` · `dos-resistance`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — underfunded `_dstGasForCall` causes destination failure; LayerZero STORES the message and **permanently blocks** the source→dest channel for all future messages |
| **Protocol** | [Decent](https://code4rena.com/reports/2024-01-decent) — `DecentEthRouter` LayerZero OFT bridge |
| **Vulnerable code** | `DecentEthRouter._getCallParams` — `gasAmount = GAS_FOR_RELAY + _dstGasForCall` with no minimum |
| **Bug class** | Missing input validation on cross-chain gas budget |
| **Finding** | Code4rena — Decent, 2024-01 · #30560 (H-02) · reporter **iamandreiski** |
| **Report** | [2024-01-decent](https://code4rena.com/reports/2024-01-decent) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/30560-h-02-due-to-missing-checks-on-minimum-gas-passed-through-lay.md) |
| **Status** | Audit finding — acknowledged; team moved to LZ v2. Reproduced as local synthetic with mock LZ STORED semantics. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Adapter gas is `100_000 + _dstGasForCall` with **no floor** on the user parameter.
2. A malicious or mistaken user can pass ~1000 → destination OOGs / fails.
3. LayerZero treats uncaught failures as **STORED**, blocking the entire path until cleared.
4. HARM in the PoC: underfunded bridge STORES the path; a later well-funded honest message cannot deliver.

---

## The vulnerable code

From `decentxyz/decent-bridge@7f90fd4` `src/DecentEthRouter.sol`:

```solidity
uint256 GAS_FOR_RELAY = 100000;
gasAmount = GAS_FOR_RELAY + _dstGasForCall; // @> VULN: no minimum on _dstGasForCall
adapterParams = abi.encodePacked(PT_SEND_AND_CALL, gasAmount);
```

**Fix (judge):** enforce a **minimum** at the source transaction level **and** a **maximum gas consumed** at the executor so a failure can still be stored without OOG'ing the store path.

---

## Root cause

Cross-chain gas is a safety-critical parameter left to the caller. LayerZero's path-level STORED semantics turn a single underfunded message into a permanent channel DoS — not a one-off failed transfer.

---

## Preconditions

- User (or attacker) can call `bridge` / `bridgeWithPayload` with arbitrary `_dstGasForCall`.
- Destination work needs more gas than `100_000 + underfunded` (especially Arbitrum / payload calls).

---

## Attack walkthrough

1. Attacker bridges with `_dstGasForCall = 1000` → total gas 101_000.
2. Destination app requires ≥150k for its work → execution fails.
3. Mock LZ marks path STORED (mirrors LZ INFLIGHT→STORED on uncaught errors).
4. Subsequent honest, well-funded bridge on the same path is blocked.

---

## Diagrams

```mermaid
flowchart TD
    A["User/attacker sets _dstGasForCall too low"] --> B["gasAmount = 100k + user value"]
    B --> C["Destination execution OOGs or reverts"]
    C --> D["LZ marks message STORED"]
    D --> E["Channel blocked for all future msgs on path"]
    E --> F["HARM: permanent cross-chain DoS"]
```

```mermaid
sequenceDiagram
    participant U as User
    participant R as DecentEthRouter
    participant LZ as MockLzEndpoint
    participant D as DestinationApp
    U->>R: bridgeWithPayload dstGas=1000
    R->>LZ: deliver gasLimit=101000
    LZ->>D: call with low gas
    D-->>LZ: fail
    LZ->>LZ: pathStatus = STORED
    U->>R: bridgeWithPayload dstGas=200000
    R->>LZ: deliver
    LZ-->>R: revert channel blocked
```

## Remediation

```diff
  uint256 GAS_FOR_RELAY = 100000;
+ require(_dstGasForCall >= MIN_DST_GAS_FOR_CALL, "dst gas too low");
  gasAmount = GAS_FOR_RELAY + _dstGasForCall;
  // plus executor-side max gas so failures remain storable
```

## Fix

**Enforce a minimum destination gas before packing the LayerZero adapter params.**
`_getCallParams` now requires `_dstGasForCall >= MIN_DST_GAS_FOR_CALL` (200_000) before it adds
`GAS_FOR_RELAY`, so every message carries at least 300_000 gas to the destination. The router
gains one constant at the end of the contract; no state variable, function or signature changes.

```diff
         uint256 GAS_FOR_RELAY = 100000;
-        gasAmount = GAS_FOR_RELAY + _dstGasForCall; // @> VULN: no minimum on _dstGasForCall — user can underfund destination gas
-        // FIX: require(_dstGasForCall >= MIN_DST_GAS); and/or cap executor gas
+        require(_dstGasForCall >= MIN_DST_GAS_FOR_CALL, "dst gas too low"); // FIX: floor on the user-supplied destination gas
+        gasAmount = GAS_FOR_RELAY + _dstGasForCall; // now always >= 300_000
         adapterParams = abi.encodePacked(PT_SEND_AND_CALL, gasAmount);
     }
@@
         uint256 GAS_FOR_RELAY = 100000;
         return GAS_FOR_RELAY + _dstGasForCall;
     }
+
+    uint256 public constant MIN_DST_GAS_FOR_CALL = 200_000; // FIX: LayerZero's 200k default, on top of GAS_FOR_RELAY
 }
```

**Why it stops the exploit.** The attack sends a message with `_dstGasForCall = 1000`, 101_000 gas
in total, which the destination cannot execute, so the endpoint marks the path STORED and the
honest 200_000 follow-up is refused. With the fix the bridge call reverts on the source with
`dst gas too low` before anything reaches the endpoint: `storedCount` stays 0, the path is not
blocked, and the same honest follow-up is delivered and executes (`executions` = 1).

**Provenance.** The fix is the judge's recommendation on the finding
([comment](https://github.com/code-423n4/2024-01-decent-findings/issues/525#issuecomment-1923713863)):
a minimum enforced at the source transaction, combined with a cap on the gas the executor's
arbitrary call may use. Decent acknowledged the finding and said it does not apply to LayerZero
v2, which they moved to; the public `decent-bridge` branches still pack `GAS_FOR_RELAY +
_dstGasForCall` with no floor, so there is no code fix to adopt. This PoC's destination is a fixed
app with no arbitrary call, so the patch implements only the source-side minimum; in the real
router the executor cap is still needed. The floor is LayerZero's 200k default destination gas
from its integration checklist, added on top of the 100k `GAS_FOR_RELAY`: the PoC's destination
app uses about 222k gas, so a 200k total would still fail here. The reporter's recommendation
(compare `_dstGasForCall` with `nativeFee + zroFee`) compares a gas amount with fees in wei and
was not used.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/30560-h-02-due-to-missing-checks-on-minimum-gas-passed-through-lay.sol](patch/src/test/30560-h-02-due-to-missing-checks-on-minimum-gas-passed-through-lay.sol);
[test/30560-h-02-due-to-missing-checks-on-minimum-gas-passed-through-lay_patch.sol](test/30560-h-02-due-to-missing-checks-on-minimum-gas-passed-through-lay_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_underfunded_gas_blocks_channel` (control, original code) | PASS: path STORED, `storedCount` 1, honest message blocked, 0 executions |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `dst gas too low`; path not STORED, `storedCount` 0; the honest 200_000 message is then delivered (1 execution) |
| `test_patched_bridgeAtMinimumGasStillWorks` (functionality) | PASS: 200_000 (300_000 total) and 500_000 are delivered; 199_999 reverts at the source and leaves the path open |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed router. "Go to the fix" stops on the minimum-gas check that now
reverts.

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/30560-h-02-due-to-missing-checks-on-minimum-gas-passed-through-lay_exp
forge test -vvv
# Fully local -- mock LZ STORED channel, no fork.
```

## Sources

- AuditVault finding: [30560-h-02-due-to-missing-checks-on-minimum-gas-passed-through-lay.md](https://github.com/Auditware/AuditVault/blob/main/findings/30560-h-02-due-to-missing-checks-on-minimum-gas-passed-through-lay.md)
- Code4rena report: [2024-01-decent](https://code4rena.com/reports/2024-01-decent)
- Vulnerable repo: [decentxyz/decent-bridge@7f90fd4](https://github.com/decentxyz/decent-bridge/blob/7f90fd4489551b69c20d11eeecb17a3f564afb18/src/DecentEthRouter.sol) — `_getCallParams`
- LayerZero messaging properties: STORED blocks subsequent messages on the path
