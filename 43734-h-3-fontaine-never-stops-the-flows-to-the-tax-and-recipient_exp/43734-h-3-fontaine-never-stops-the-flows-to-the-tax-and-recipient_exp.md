# Superfluid Locking — `Fontaine` never stops flows; deposit buffer is permanently lost

> **Vulnerability classes:** vuln/lifecycle/missing-close · vuln/funds/locked · vuln/streaming/buffer

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/43734-h-3-fontaine-never-stops-the-flows-to-the-tax-and-recipient_exp.sol](test/43734-h-3-fontaine-never-stops-the-flows-to-the-tax-and-recipient_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/43734-h-3-fontaine-never-stops-the-flows-to-the-tax-and-recipient.md -->
<!-- date: 2024-11 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/sherlock` · `has/github` · `has/poc` · `severity/high` · `sector/lending` · `sector/perpetuals` · `sector/streaming` · genome: `frozen-funds` · `locked-funds` · `liquidation-underwater`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Superfluid 4-hour deposit buffer reserved on flow open is never reclaimed; recipient and tax pool are shorted |
| **Protocol** | [Superfluid Locking Contract](https://github.com/sherlock-audit/2024-11-superfluid-locking-contract) — `Fontaine.initialize` |
| **Vulnerable code** | Flows opened in `initialize` with no stop/reclaim path |
| **Bug class** | Missing lifecycle close / permanent buffer lock |
| **Finding** | Sherlock — 2024-11-superfluid-locking-contract · #43734 (H-3) · reporter **0x73696d616f** |
| **Report** | [2024-11-superfluid-locking-contract-judging](https://github.com/sherlock-audit/2024-11-superfluid-locking-contract-judging) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/43734-h-3-fontaine-never-stops-the-flows-to-the-tax-and-recipient.md) |
| **Status** | Audit finding. Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Superfluid reserves **4 hours of flow rate** as a deposit buffer when a flow opens.
2. `Fontaine.initialize` opens a tax `distributeFlow` and a recipient `createFlow`.
3. There is **no** function to stop those flows and reclaim the buffer.
4. After the unlock period, only the free balance streams out; the buffer is lost forever to recipient/tax.

---

## The vulnerable code

```solidity
FLUID.distributeFlow(address(this), TAX_DISTRIBUTION_POOL, taxFlowRate);
FLUID.createFlow(unlockRecipient, unlockFlowRate); // @> VULN: never stopped / buffer never reclaimed
// no endUnlock / stopFlow path exists on Fontaine
```

**Fix (per report):** add a way to stop the flow and receive the deposit back.

---

## Root cause

Streaming lifecycle is half-implemented: open without close. Superfluid's
solvency buffer is only returned on close; without close it is stranded.

## Preconditions

- User unlocks Fluid via Locker with a **non-null** unlocking period (Fontaine path).

## Attack walkthrough

1. Locker funds Fontaine with 10_000e18 and calls `initialize`.
2. Tax + recipient flows open; ~3.2e18 reserved as buffer (finding's numbers).
3. Unlock period elapses; free balance streams to recipient/tax.
4. Buffer remains locked on Fontaine — permanent shortfall of ~3.2e18.

## Diagrams

```mermaid
flowchart TD
  A["Fontaine funded 10000e18"] --> B["initialize: open tax + recipient flows"]
  B --> C["4h buffer reserved from balance"]
  C --> D["stream free balance over unlock period"]
  D --> E["recipient + tax receive free balance only"]
  C --> F["buffer still locked"]
  F --> G["no stopFlow path — permanent loss"]
```

## Impact

Recipient and tax distribution pool never receive the buffer component of the
unlock. Material shortfall on every vesting unlock that uses Fontaine flows.

## Sources

- [AuditVault finding #43734](https://github.com/Auditware/AuditVault/blob/main/findings/43734-h-3-fontaine-never-stops-the-flows-to-the-tax-and-recipient.md)
- [Sherlock 2024-11-superfluid-locking-contract judging #36](https://github.com/sherlock-audit/2024-11-superfluid-locking-contract-judging/issues/36)
- Reduced source: [Fontaine.sol](https://github.com/sherlock-audit/2024-11-superfluid-locking-contract/blob/main/fluid/packages/contracts/src/Fontaine.sol#L61) · Superfluid buffer docs

## Fix

**Add terminateUnlock to stop the flows and return the buffer.** `Fontaine` gains `terminateUnlock()`, which stops the tax and recipient flows, reclaims the Superfluid deposit buffer, and forwards the leftover to the recipient. `initialize` keeps the same signature and still opens both flows. This is the close Superfluid shipped ([fluid PR #8](https://github.com/superfluid-finance/fluid/pull/8)).

```diff
         balanceOf[outflowTo[from]] += toRecipient;
         balanceOf[taxPool] += toTax;
     }
+
+    /// @dev SuperToken-style transfer used by terminateUnlock to forward the
+    ///      reclaimed buffer. The original mock had no transfer.
+    function transfer(address to, uint256 amount) external returns (bool) {
+        require(balanceOf[msg.sender] >= amount, "bal");
+        balanceOf[msg.sender] -= amount;
+        balanceOf[to] += amount;
+        return true;
+    }
 }
 
-    // Intentionally NO stop / reclaim function — that is the bug.
+    /// @dev Protocol fix (superfluid-finance/fluid PR #8): stop the flows so the
+    ///      Superfluid deposit buffer is returned, then forward the leftover.
+    ///      This reduction has no unlockPeriod/endDate, so the 1-day early-end
+    ///      window is omitted; stopFlow is the mock's close for both streams.
+    function terminateUnlock() external {
+        FLUID.stopFlow(recipient);
+        uint256 leftoverBalance = FLUID.balanceOf(address(this));
+        if (leftoverBalance > 0) {
+            FLUID.transfer(recipient, leftoverBalance);
+        }
+    }
 }
```

**Why it stops the exploit.** `Exploit.run()` still funds Fontaine with 10000e18, still opens the tax and recipient flows, and still streams only the free balance. After that settle, 3.2e18 remains reserved as the 4-hour buffer, the same shortfall as the original run. `terminateUnlock` then calls `stopFlow`, which returns that buffer to Fontaine, and the leftover is transferred to the recipient. `lockedBuffer` ends at 0 and recipient plus tax hold the full 10000e18.

**Provenance.** Sherlock H-3 recommended adding a way to stop the flow and receive the deposit back. Superfluid shipped `terminateUnlock` in [fluid PR #8](https://github.com/superfluid-finance/fluid/pull/8). The first draft paid early-end compensation and underflowed after `endDate`; the later locker `Fontaine` stops the streams and transfers leftover to the recipient. This reduction has no `unlockPeriod` or `endDate`, and the mock SuperToken had no `transfer`, so the patch adds `terminateUnlock` on top of the mock's existing `stopFlow` and a mock `transfer`. The 1-day early-end window is omitted because the model has no end date. `Exploit.run()` never calls a close, so the patched Playground runs that same `run()` and then `terminateUnlock`.

**Verified with Foundry.** The patched copy is [patch/src/test/43734-h-3-fontaine-never-stops-the-flows-to-the-tax-and-recipient.sol](patch/src/test/43734-h-3-fontaine-never-stops-the-flows-to-the-tax-and-recipient.sol). [test/43734-h-3-fontaine-never-stops-the-flows-to-the-tax-and-recipient_patch.sol](test/43734-h-3-fontaine-never-stops-the-flows-to-the-tax-and-recipient_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: ~3.2e18 buffer stays locked; recipient+tax receive less than 10000e18 |
| `test_control_stopReclaimsBuffer` (control, mock `stopFlow`) | PASS: stopping the flow returns the buffer to Fontaine |
| `test_patched_exploitBlocked` (same `run()`, patched code) | PASS: after `run()` the ~3.2e18 buffer is still reserved; after `terminateUnlock` `lockedBuffer` is 0 and recipient+tax hold 10000e18 |
| `test_patched_terminateUnlockReclaimsBuffer` (functionality) | PASS: `initialize` still reserves the buffer, settle still pays the free balance, and `terminateUnlock` pays out the full 10000e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched**. The patched run is the same `run()`, then `terminateUnlock`. "Go to the fix" stops on `FLUID.stopFlow` inside `terminateUnlock`.
