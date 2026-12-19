# Livepeer — Underflow in updateTranscoderWithFees can cause corrupted data and loss of winning tickets

> **Vulnerability classes:** see taxonomy below

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/27047-h-01-underflow-in-updatetranscoderwithfees-can-cause-corrupt_exp.sol](test/27047-h-01-underflow-in-updatetranscoderwithfees-can-cause-corrupt_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/27047-h-01-underflow-in-updatetranscoderwithfees-can-cause-corrupt.md -->
<!-- date: 2023-08 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — MathUtils used on PreciseMath cut rate underflows; winning-ticket redeem DoS after skipped reward; 1000 FEE locked |
| **Protocol** | Livepeer |
| **Finding** | Code4rena · reporter **VAD37** |
| **Report** | [https://code4rena.com/reports/2023-08-livepeer](https://code4rena.com/reports/2023-08-livepeer) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/27047-h-01-underflow-in-updatetranscoderwithfees-can-cause-corrupt.md) |
| **Status** | Audit finding — reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident.

---

## TL;DR

1. treasuryRewardCutRate stored as PreciseMathUtils % (1e27).\n2. updateTranscoderWithFees uses MathUtils.percOf (1e6).\n3. 10% cut (1e26) → treasuryRewards >> rewards → underflow.\n4. Ticket redeem after skipped reward always reverts; ticket expires; fees lost.

## Diagrams

```mermaid
flowchart TD
    A[Setup vulnerable state] --> B[Trigger vulnerable path]
    B --> C[Harm asserted in run]
```

## Impact

MathUtils used on PreciseMath cut rate underflows; winning-ticket redeem DoS after skipped reward; 1000 FEE locked

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/27047-h-01-underflow-in-updatetranscoderwithfees-can-cause-corrupt.md)
- [Code4rena report](https://code4rena.com/reports/2023-08-livepeer)
- Reduced synthetic: `test/27047-h-01-underflow-in-updatetranscoderwithfees-can-cause-corrupt.sol` (C2 local-deploy)

## Fix

**Compute the treasury reward cut with PreciseMathUtils.** `updateTranscoderWithFees` takes the treasury cut with `PreciseMathUtils.percOf` (divisor 1e27), the same scale `setTreasuryRewardCutRate` already checks. Storage layout and the external interface are unchanged. This is the fix Livepeer shipped ([protocol PR 624](https://github.com/livepeer/protocol/pull/624)).

```diff
         if (t.lastRewardRound < currentRound - 1) {
-            // VERBATIM vulnerable line — MathUtils used instead of PreciseMathUtils
-            uint256 treasuryRewards = MathUtils.percOf(rewards, treasuryRewardCutRate); // @> VULN: MathUtils (1e6) on PreciseMath cut (1e27) → treasuryRewards >> rewards
-            // FIX: uint256 treasuryRewards = PreciseMathUtils.percOf(rewards, treasuryRewardCutRate);
-            // rewards = rewards.sub(treasuryRewards) — underflows when treasuryRewards > rewards
-            rewards = rewards - treasuryRewards; // underflows / reverts under 0.8 checked math
+            // livepeer/protocol#624: the cut rate is a PreciseMathUtils percentage (1e27)
+            uint256 treasuryRewards = PreciseMathUtils.percOf(rewards, treasuryRewardCutRate); // 10% of rewards (1e26 / 1e27), not rewards * 1e20
+            // MathUtils.percOf divides by 1e6 and makes treasuryRewards larger than rewards.
+            // rewards = rewards.sub(treasuryRewards) — treasuryRewards is now at most rewards
+            rewards = rewards - treasuryRewards; // 10% treasury cut; the rest stays as rewards
         }

-        // Accounting updates that never run when the underflow reverts:
+        // Accounting updates run once the cut uses the same 1e27 scale:
         t.cumulativeFees = t.cumulativeFees + rewards;
         t.lastRewardRound = currentRound;
```

**Why it stops the exploit.** The attack redeems a round-9 winning ticket in round 10 after the transcoder skipped that round's reward (`lastRewardRound` is 8). The recompute sets `rewards` to the 1000 FEE and applies the 10% cut (`1e26`). `MathUtils.percOf` divides by `1e6`, so `treasuryRewards` is `rewards * 1e20` and `rewards - treasuryRewards` underflows; the redeem reverts, the run expires the ticket, and the 1000 FEE stays in the broker. `PreciseMathUtils.percOf` divides by `1e27`, so the cut is 100 FEE and 900 FEE remains. `cumulativeFees` becomes 900 FEE, `lastRewardRound` advances to 10, and the transcoder is paid the 1000 FEE. `Exploit.run` then hits `require(redeemReverted, "redeem should underflow-revert")` and the whole call reverts, so the ticket is not expired and the 1000 FEE is not locked by that run.

**Provenance.** Code4rena H-01 (VAD37) recommended this library change, and Livepeer shipped it in [protocol PR 624](https://github.com/livepeer/protocol/pull/624) (`BondingManager.sol`, commit `240b29f`): `MathUtils.percOf` becomes `PreciseMathUtils.percOf`. The PoC is a reduction: `rewards` is the fee amount, and the full 1000 FEE is transferred to the transcoder while the cut is recorded only in `cumulativeFees`. The patch changes that call and the comments that described the underflow as the live behavior. `updateTranscoderWithFeesFixed` is left as the original control helper.

**Verified with Foundry.** The patched copy is [patch/src/test/27047-h-01-underflow-in-updatetranscoderwithfees-can-cause-corrupt.sol](patch/src/test/27047-h-01-underflow-in-updatetranscoderwithfees-can-cause-corrupt.sol); [test/27047-h-01-underflow-in-updatetranscoderwithfees-can-cause-corrupt_patch.sol](test/27047-h-01-underflow-in-updatetranscoderwithfees-can-cause-corrupt_patch.sol) runs the same `Exploit` against it.

```bash
cd 27047-h-01-underflow-in-updatetranscoderwithfees-can-cause-corrupt_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_underflow_DoS_loses_winning_ticket` (control, original code) | PASS: redeem reverts, ticket expires, transcoder paid 0, 1000 FEE (`1000000000000000000000`) locked in the broker |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `redeem should underflow-revert`; round stays 10, ticket not expired, broker still holds 1000 FEE, transcoder paid 0 |
| `test_patched_skippedRewardRedeemPaysTranscoder` (honest redeem) | PASS: transcoder paid 1000 FEE, `cumulativeFees` 900 FEE, `lastRewardRound` 10, ticket redeemed |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `BondingManager`. "Go to the fix" stops on `PreciseMathUtils.percOf`, where the 10% cut of the 1000 FEE reward is 100 FEE.
