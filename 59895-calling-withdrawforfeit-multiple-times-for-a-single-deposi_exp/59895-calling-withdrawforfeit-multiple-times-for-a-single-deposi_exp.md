# Epoch Island: withdrawForfeit recomputes the forfeit on an un-scaled reward base, so partial forfeits over-repay

> **Vulnerability classes:** vuln/reward-accounting · vuln/missing-state-scaling
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/59895-calling-withdrawforfeit-multiple-times-for-a-single-deposit.md -->

## Root cause

forfeitReward is computed as `(earned + rewardTokensClaimed) * percentage / 1e18`, but rewardTokensClaimed is never reduced as the deposit is partially forfeited. Forfeiting in multiple partial steps recomputes the forfeit against the un-scaled base each time, so the user repays more rewardToken (150 vs the fair 100) than they ever received.

```solidity
    // VERBATIM vulnerable path from Vepoch.sol::withdrawForfeit().
    function withdrawForfeit(uint256 _depositId, uint256 percentage) external {
        uint256 forfeitReward = ((earned[_depositId] + rewardTokensClaimed[_depositId]) * percentage) / 1e18; // @>
        rewardToken.transferFrom(msg.sender, address(this), forfeitReward);
```

## Why it's exploitable here

- Each partial forfeit recomputes against the full, un-reduced reward base.
- `rewardTokensClaimed` is never decreased as the deposit is partially forfeited.
- Summed over multiple partial steps, the user repays strictly more than a single full forfeit would cost.

## Attack path

```mermaid
flowchart TD
  A["User forfeits a deposit in partial steps"] --> B["forfeit = (earned + rewardTokensClaimed) * pct"]
  B --> C["rewardTokensClaimed never scaled down"]
  C --> D["Each step recomputes on the full base"]
  D --> E["User over-repays 50 reward tokens (150 vs 100)"]
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `Vepoch`:

1. **Line 90** — **VULN.** the forfeit uses (earned + rewardTokensClaimed) * percentage, but rewardTokensClaimed is not scaled down per partial forfeit.
2. **Line 91** — the computed forfeitReward is pulled from the user via transferFrom.
3. **Line 92** — totalForfeitPaid accumulates; across multiple partial steps the user over-repays by the un-scaled excess.

## PoC

Registry (Foundry, local deploy — exploit path + a fixed-variant control):

```bash
cd 59895-calling-withdrawforfeit-multiple-times-for-a-single-deposi_exp
forge test -vv
```

Expected: both tests PASS — the exploit test forfeits in partial steps and asserts 50 tokens of over-repayment; the fixed version scales the base so total repayment equals the fair 100. The browser EVM Playground is served at `/hacks/59895-calling-withdrawforfeit-multiple-times-for-a-single-deposi/`.

## Remediation

Scale `rewardTokensClaimed` (and the reward base) down by the forfeited percentage so partial forfeits sum to a single full forfeit.

## Fix

**Take each forfeit out of the deposit's reward base.** `withdrawForfeit` still computes the
forfeit as `(earned + rewardTokensClaimed) * percentage`, but now uses it up: pending `earned`
rewards cover it first, and the part paid back from the wallet is subtracted from
`rewardTokensClaimed`. Only `withdrawForfeit` changes; the storage layout and the interface stay
the same. This is the fix Epoch Island shipped: the verified
[mainnet vEPOCH contract](https://etherscan.io/address/0x731a2572b1cf56cfb804c74555715c8c8b5e980b#code)
contains it.

```diff
     function withdrawForfeit(uint256 _depositId, uint256 percentage) external {
         uint256 forfeitReward = ((earned[_depositId] + rewardTokensClaimed[_depositId]) * percentage) / 1e18; // @>
-        rewardToken.transferFrom(msg.sender, address(this), forfeitReward);
+        if (forfeitReward > earned[_depositId]) {
+            // Pending rewards cover part of the forfeit; the rest is paid back from the wallet.
+            uint256 fromWallet = forfeitReward - earned[_depositId];
+            rewardTokensClaimed[_depositId] -= fromWallet; // FIX: the repaid amount leaves the reward base
+            earned[_depositId] = 0;
+            rewardToken.transferFrom(msg.sender, address(this), fromWallet);
+        } else {
+            earned[_depositId] -= forfeitReward; // FIX: forfeit taken from pending rewards
+        }
         totalForfeitPaid += forfeitReward;
 
         // Unlock `percentage` of the still-locked staked EPOCH.
         uint256 unlocked = (staked[_depositId] * percentage) / 1e18;
         staked[_depositId] -= unlocked;
-        // BUG: rewardTokensClaimed[_depositId] is never scaled down here, so the
-        // next partial forfeit re-charges against the full original base.
     }
```

**Why it stops the exploit.** The attack forfeits one deposit (0 pending, 100 claimed) in two
steps. The first step (50%) costs 50 and now lowers `rewardTokensClaimed` from 100 to 50, so the
second step (the remaining 100%) is charged on 50, not on 100. The total is 50 + 50 = 100, the
same as one full forfeit: the excess is 0, nothing is marked at the probe, and the user keeps 100
of its 200 reward tokens instead of 50.

**Provenance.** Quantstamp reports the finding fixed in commit `3f95022` ("`rewardTokensClaimed`
is now updated"); that repository is not public, but the verified mainnet `VEpoch` has the fixed
`withdrawForfeit`. The patch uses its logic with one correction: the shipped code sets `earned`
to 0 before computing the transfer amount `forfeitReward - earned`, so it pulls the whole
forfeit from the wallet even when pending rewards covered part of it. The patch computes the
wallet part first. In the shipped code the percentage is derived from the deposit tokens being
removed; this PoC's double takes it as an argument, which the patch keeps. The vulnerable double
pulled the whole forfeit from the wallet; with the fix, pending rewards are used first, as in the
shipped contract. The write-up's Remediation (scale the base by the percentage) has the same
effect on the reward base.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/59895-calling-withdrawforfeit-multiple-times-for-a-single-deposi.sol](patch/src/test/59895-calling-withdrawforfeit-multiple-times-for-a-single-deposi.sol);
[test/59895-calling-withdrawforfeit-multiple-times-for-a-single-deposi_patch.sol](test/59895-calling-withdrawforfeit-multiple-times-for-a-single-deposi_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_multiStepForfeit_overpays` (control, original code) | PASS: two-step forfeit costs 150 vs 100 for one full forfeit, 50 over-paid |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: two-step forfeit costs 100, excess 0, 0 marked at the probe; user keeps 100 of 200, `rewardTokensClaimed` 0 |
| `test_patched_partialForfeitsMatchFullForfeit` (functionality) | PASS: with 40 pending + 60 claimed, one full forfeit and a 50%-then-rest forfeit both take 60 from the wallet; pending rewards alone can cover a partial forfeit |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the line that takes the 50 repaid in
the first step out of `rewardTokensClaimed`.

## References

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/59895-calling-withdrawforfeit-multiple-times-for-a-single-deposit.md
