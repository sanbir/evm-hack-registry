# Cove: the target-weight check ignores a pending redeem

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/wrong-condition · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57954-h-02-the-target-weight-check-does-not-account-for-redeem-req.md -->
<!-- date: 2024-12 -->

## Key info

| | |
|---|---|
| **Protocol** | Cove basket manager |
| **Finding** | Pashov H-02, AuditVault 57954 |
| **Vulnerable code** | `BasketManager._isTargetWeightMet` |
| **Harm** | A 600 base redeem makes the quoted weight 16 percent against a 10 percent target. The 6 percent gap is over the 5 percent cap, the rebalance returns false, and the 600 stays in the basket |
| **Chain** | local synthetic |

## TL;DR

`_isTargetWeightMet` prices each asset from `basketBalances` and compares that weight with the proposed target. Pending redeems are still inside the balance. A book of 10000 with 1000 of free base and a 600 redeem quotes base at 1600, which is 16 percent. The target is 10 percent. The deviation is 600 basis points and the cap is 500, so `proposeRebalance` returns false and does not pay the redeemer. Quoting `baseBalance - pendingRedeem` is 10 percent, deviation 0, and the same call pays the 600.

## The vulnerable code

```solidity
uint256 assetValueInUSD = baseBalance;
// @> VULN: assetValueInUSD still includes pendingRedeem, so the weight check ignores it
afterTradeWeight = (assetValueInUSD * WEIGHT_PRECISION) / totalValue;
if (deviation > MAX_WEIGHT_DEVIATION) return false;
```

The fix quotes `baseBalance - pendingRedeem` before the division.

## Root cause

Assets already owed to redeemers are not free inventory. The weight check treats them as if the basket still chooses to hold them. A redeem larger than the 5 percent band makes an otherwise on-target book look off-target, and the rebalance that would settle the redeem refuses to run.

## Preconditions

Total value is 10000 ether. Free base starts at 1000 ether, target weight 1000 of 10000 (10 percent), max deviation 500 (5 percent). The redeem is 600 ether, minted into the basket during `run()`. The quote is 1:1 with the token amount. `run()` does not warp.

## Attack walkthrough

1. `queueRedeem` adds 600 to `baseBalance` and to `pendingRedeem`. The basket's token balance becomes 1600.
2. `proposeRebalance` sets `afterTradeWeight` to `1600 * 10000 / 10000 = 1600`.
3. Deviation against 1000 is 600, which is greater than 500, so the function returns false.
4. No transfer runs. The redeemer balance stays 0. The basket still holds 1600.
5. The 600 that arrived in this call is the locked redeem. The other 1000 was already inventory.

The control subtracts 600 before the quote. Weight is 1000, deviation is 0, and the redeemer receives 600. The basket is left holding the original 1000.

## Diagrams

```mermaid
flowchart TD
    A["Book is 10000 with 1000 free base and a 10 percent target"] --> B["Queue a 600 base redeem into the same balance"]
    B --> C["VULN: weight uses 1600 and ignores the pending redeem"]
    C --> D["16 percent versus 10 percent is a 6 percent deviation"]
    D --> E["Cap is 5 percent, so proposeRebalance returns false"]
    E --> F["The 600 stays in the basket and the redeemer is paid 0"]
    F --> G["Control subtracts the 600, deviation is 0, and the redeemer is paid"]
```

## Impact

The redeemer does not receive 600. Those assets sit in the basket until a rebalance can pass the weight check, and this check cannot pass while the redeem itself is what pushes the weight through the 5 percent band. The control pays the 600.

## Fix

**Raise the base asset's target weight by the share owed to pending redeems.** `proposeRebalance`
compares the quoted weight with an adjusted target instead of the configured one. When a redeem is
pending, the base target becomes `((totalValue - pendingRedeem) * targetWeight / 1e4 + pendingRedeem) * 1e4 / totalValue`.
With no redeem pending it stays `targetWeight`. Nothing else changes: the quote, the 500 bps cap,
the payout path, the storage layout and the interface are as before. This is the fix Cove shipped
([cove-contracts-core commit 6496eeb, PR #197](https://github.com/Storm-Labs-Inc/cove-contracts-core/commit/6496eeb84bb3f6c1f06c97f2158200cf36d08149)).

```diff
     function proposeRebalance() external returns (bool) {
         uint256 assetValueInUSD = baseBalance;
-        // @> VULN: assetValueInUSD still includes pendingRedeem, so the weight check ignores it
+        // FIX: as in Cove's fix, the base target is raised by the share of the book owed to pending redeems
         afterTradeWeight = (assetValueInUSD * WEIGHT_PRECISION) / totalValue;
-        // FIX: quote baseBalance - pendingRedeem
-        deviation = afterTradeWeight > targetWeight ? afterTradeWeight - targetWeight : targetWeight - afterTradeWeight;
+        uint256 adjustedTarget = pendingRedeem == 0 ? targetWeight
+            : ((totalValue - pendingRedeem) * targetWeight / WEIGHT_PRECISION + pendingRedeem) * WEIGHT_PRECISION / totalValue;
+        deviation = afterTradeWeight > adjustedTarget ? afterTradeWeight - adjustedTarget : adjustedTarget - afterTradeWeight;
         if (deviation > MAX_WEIGHT_DEVIATION) {
             met = false;
             return false;
```

**Why it stops the exploit.** The harm is the redeem staying locked because the redeem itself pushes
the base weight out of the band. With the fix, the 600 redeem raises the base target from 1000 bps to
`(9400 * 10% + 600) / 10000` = 1540 bps. The quote is still 1600 bps, so the deviation is 60 bps, inside the
500 bps cap. The rebalance goes ahead, the redeemer is paid 600 and the basket keeps its free 1000.
The run's own check that the rebalance was rejected (`require(rebalanceOk == false)`) then reverts with
`rebalance was allowed`. Real drift is still caught: 1600 of base with no redeem pending is 600 bps
from the configured target and is rejected.

**Provenance.** Pashov's recommendation is to account for the total redeem request in
`_isTargetWeightMet`. Cove did it in commit 6496eeb: for a basket with pending redeems, the base
asset's target becomes `(remainingSupply * target / 1e4 + pendingRedeems) * 1e4 / totalSupply`, and
the other assets' targets are scaled by `remainingSupply / totalSupply`. The PoC has one asset and a
1:1 quote, so the patch applies the base-asset formula in value terms (`totalValue` in place of the
supply, `pendingRedeem` in place of the pending shares). The PoC's `BasketFixed` control uses a
different route, subtracting the redeem from the quote. The patch follows the shipped fix instead.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57954-h-02-the-target-weight-check-does-not-account-for-redeem-req.sol](patch/src/test/57954-h-02-the-target-weight-check-does-not-account-for-redeem-req.sol).
[test/57954-h-02-the-target-weight-check-does-not-account-for-redeem-req_patch.sol](test/57954-h-02-the-target-weight-check-does-not-account-for-redeem-req_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_rebalanceRejectsAndLocks600` (control, original code) | PASS: weight 1600 bps, deviation 600 bps, rebalance rejected, 1600 left in the basket, redeemer paid 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `rebalance was allowed`. On the same state the deviation is 60 bps, the redeemer is paid 600 and the basket keeps 1000 |
| `test_patched_noRedeemUsesConfiguredTarget` (functionality) | PASS: with no redeem pending, the on-target book passes with deviation 0 |
| `test_patched_weightCheckStillRejectsRealDrift` (functionality) | PASS: 1600 of base with no redeem pending is 600 bps off and is rejected |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed basket. "Go to the fix" stops on the adjusted target, 1540 bps for the 600 redeem.

## How to reproduce

```bash
cd 57954-h-02-the-target-weight-check-does-not-account-for-redeem-req_exp
forge test -vv
```

`run()` does not warp. The control test pays 600 and leaves 1000 in the basket.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/57954-h-02-the-target-weight-check-does-not-account-for-redeem-req.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Cove-security-review_2024-12-30.md
- Protocol: Cove, reviewed December 2024
