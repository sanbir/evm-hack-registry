# Decent — Failed `execute` refunds a phantom source-adapter address

> **Vulnerability classes:** vuln/wrong-condition · impact/loss-of-funds/direct-drain · genome/bridge-message-validation

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/30561-h-03-when-decentbridgeexecutorexecute-fails-funds-will-be-se_exp.sol](test/30561-h-03-when-decentbridgeexecutorexecute-fails-funds-will-be-se_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/30561-h-03-when-decentbridgeexecutorexecute-fails-funds-will-be-se.md -->
<!-- date: 2024-01 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `sector/bridge` · genome: `wrong-condition` · `direct-drain` · `bridge-message-validation`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — when the destination target call fails, the full bridged amount is refunded to the **source-chain adapter address** (not the user), which is not a contract on the destination → permanent fund loss |
| **Protocol** | [Decent](https://code4rena.com/reports/2024-01-decent) — `DecentEthRouter` + `DecentBridgeExecutor` |
| **Vulnerable code** | `_getCallParams` encodes `msg.sender` as `from`; `_executeWeth`/`_executeEth` refund `from` on failure |
| **Bug class** | Wrong refund recipient in cross-chain failure path |
| **Finding** | Code4rena — Decent, 2024-01 · #30561 (H-03) · reporter **ZdravkoHr** |
| **Report** | [2024-01-decent](https://code4rena.com/reports/2024-01-decent) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/30561-h-03-when-decentbridgeexecutorexecute-fails-funds-will-be-se.md) |
| **Status** | Audit finding — confirmed by Decent. Local synthetic reproduces the misdirected refund. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Source `DecentBridgeAdapter` calls the router; `_getCallParams` packs **`msg.sender` (the adapter)** as `from`.
2. Destination `onOFTReceived` → `executor.execute(_from, _to, ...)`.
3. If the target call fails, `_executeWeth` does `weth.transfer(from, amount)`.
4. Adapters are **not CREATE2-aligned** across chains → `from` is a phantom address on dest.
5. HARM in the PoC: **10 WETH** refunded to the source-adapter address; user gets nothing.

---

## The vulnerable code

```solidity
// _getCallParams (source)
payload = abi.encode(
    msgType,
    msg.sender, // @> VULN: source adapter as refund `from`
    _toAddress,
    deliverEth,
    additionalPayload
);

// _executeWeth (destination) on failure
if (!success) {
    weth.transfer(from, amount); // @> VULN: refunds wrong chain's address
    return;
}
```

**Fix:** pass / refund the real user (e.g. destination recipient or an explicit refund address), never the source adapter.

---

## Root cause

The payload's `from` was intended as "original user" but is actually the immediate `msg.sender` on the source (the adapter). The failure refund path trusts that field without translating it to a destination-valid user address. Non-CREATE2 deployments make same-address recovery impossible.

---

## Preconditions

- Cross-chain transfer with payload (UTB / adapter path) so `from` is the adapter.
- Destination target call fails (revert / OOG / bad calldata).
- Adapter addresses differ across chains (true for audited deploy scripts).

---

## Attack walkthrough

1. Source adapter builds payload → `from = sourceAdapter`.
2. Destination credits WETH and calls `execute(from, failingTarget, amount, ...)`.
3. Target reverts → executor refunds WETH to `from`.
4. WETH sits on a phantom address; user cannot recover it.

---

## Diagrams

```mermaid
flowchart TD
    A["Source adapter builds payload"] --> B["from = msg.sender = adapter"]
    B --> C["Dest executor.execute from target amount"]
    C --> D{"target.call succeeds?"}
    D -- "no" --> E["weth.transfer from amount"]
    E --> F["from is phantom on dest"]
    F --> G["HARM: full amount lost"]
```

```mermaid
sequenceDiagram
    participant SA as SourceAdapter
    participant SR as SourceRouter
    participant EX as Executor
    participant T as FailingTarget
    SA->>SR: buildPayload to=target
    Note over SR: encode from=SA
    SR-->>SA: payload
    Note over EX: dest delivery
    EX->>T: call payload
    T-->>EX: revert
    EX->>SA: weth.transfer SA amount
    Note over SA: phantom on dest — funds stuck
```

## Remediation

```diff
- executor.execute(_from, _to, deliverEth, _amount, callPayload);
+ executor.execute(_to /* or explicit user refund */, _to, deliverEth, _amount, callPayload);
```

And/or stop encoding the adapter as `from` in `_getCallParams`.

## Fix

**Carry an explicit refund address in the payload and refund it instead of the source sender.**
The source router encodes a `_refundAddress` chosen by the user right after `_toAddress`, and
`DecentBridgeExecutor` refunds that address (its `from` parameter becomes `refundAddress`) both
when the target call fails and for WETH the call leaves unused. `from` is still encoded but is no
longer paid anything. This is the fix Decent shipped in decent-bridge
([7f734da](https://github.com/decentxyz/decent-bridge/commit/7f734da4036d1d7b505aae2791a7e8a4b1d84820),
completed in [092ad9d](https://github.com/decentxyz/decent-bridge/commit/092ad9dd72356f1e42cfbc04dbec295e7f8f003a)).

```diff
     function _executeWeth(
-        address from,
+        address refundAddress,
         address target,
         uint256 amount,
         bytes memory callPayload
@@
         if (!success) {
-            weth.transfer(from, amount); // @> VULN: refunds `from` = SOURCE-chain adapter address, not the user
+            weth.transfer(refundAddress, amount); // FIX: refund the user's destination refund address, not `from`
             return;
         }
 
         uint256 remainingAfterCall = amount - (balanceBefore - weth.balanceOf(address(this)));
-        weth.transfer(from, remainingAfterCall);
+        weth.transfer(refundAddress, remainingAfterCall);
     }
 
     function execute(
-        address from,
+        address refundAddress,
@@
     function buildPayload(
         address _toAddress,
+        address _refundAddress,
         bool deliverEth,
         bytes memory additionalPayload
     ) external view returns (bytes memory payload) {
         payload = abi.encode(
             MT_ETH_TRANSFER_WITH_PAYLOAD,
-            msg.sender, // @> VULN: source BridgeAdapter encoded as refund `from` (wrong on dest)
+            msg.sender, // `from` stays the source sender; it is no longer used for refunds
             _toAddress,
+            _refundAddress, // FIX: explicit refund address chosen by the user, valid on the destination
             deliverEth,
             additionalPayload
         );
```

The rest of [patch/fix.diff](patch/fix.diff) passes the new field through: `execute` hands
`refundAddress` to `_executeWeth`, `SourceBridgeAdapter.makePayload` forwards a `refund`
argument, and `Exploit.run()`, which in this reduction also plays the user and the destination
router, passes the user as refund address, decodes the extra field and calls
`executor.execute(_refundAddress, ...)` instead of `execute(_from, ...)`.

**Why it stops the exploit.** The loss comes from the failure branch paying `from`, the source
chain's `DecentBridgeAdapter`, which has no counterpart at that address on the destination. With
the fix the failing target call returns the full 10 WETH to the user's refund address (0xBEEF);
the source-adapter address receives nothing. `run()` checks that the phantom address got the
10 WETH, so it now reverts with `refund to phantom`.

**Provenance.** The Code4rena recommendation was to pass "the user refund address" to
`executor.execute` in `onOFTReceived` instead of `_from`; Decent implemented it end to end by
adding `_refundAddress` to the payload in `_getCallParams` and renaming the executor parameter.
The patch follows those commits. Their ETH path, the LayerZero `refundAddress` change and the
`dcntEth` fallback transfer to `_refundAddress` are outside this reduction. The Remediation
sketch above (`executor.execute(_to, ...)`) is not what Decent shipped: `_to` is the target
contract, not the user.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/30561-h-03-when-decentbridgeexecutorexecute-fails-funds-will-be-se.sol](patch/src/test/30561-h-03-when-decentbridgeexecutorexecute-fails-funds-will-be-se.sol);
[test/30561-h-03-when-decentbridgeexecutorexecute-fails-funds-will-be-se_patch.sol](test/30561-h-03-when-decentbridgeexecutorexecute-fails-funds-will-be-se_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_failed_execute_refunds_wrong_address` (control, original code) | PASS: 10 WETH refunded to the source-adapter address, user gets 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `refund to phantom`; the source-adapter address holds 0 WETH |
| `test_patched_failedCallRefundsUser` (failed call, step by step) | PASS: user refunded the full 10 WETH, source-adapter address 0, executor 0 |
| `test_patched_successfulCallRefundsRemainder` (honest flow) | PASS: target pulls 4 WETH, the unused 6 WETH go to the user |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same transfer against the fixed contracts. "Go to the fix" stops on the refund that now pays the
user's refund address.

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/30561-h-03-when-decentbridgeexecutorexecute-fails-funds-will-be-se_exp
forge test -vvv
```

## Sources

- AuditVault finding: [30561-h-03-when-decentbridgeexecutorexecute-fails-funds-will-be-se.md](https://github.com/Auditware/AuditVault/blob/main/findings/30561-h-03-when-decentbridgeexecutorexecute-fails-funds-will-be-se.md)
- Code4rena report: [2024-01-decent](https://code4rena.com/reports/2024-01-decent)
- Vulnerable repo: [decentxyz/decent-bridge@7f90fd4](https://github.com/decentxyz/decent-bridge/blob/7f90fd4489551b69c20d11eeecb17a3f564afb18/src/DecentBridgeExecutor.sol) — `_executeWeth`/`_executeEth`; `DecentEthRouter._getCallParams`
