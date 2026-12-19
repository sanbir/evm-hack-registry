# ZeroLend: the first supplier withdraws 50 after bad debt and the other is left with 14

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/liquidation-logic

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41817-h-7-when-bad-debt-is-accumulated-the-loss-is-not-shared-amon.md -->
<!-- date: 2024-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Early supplier receives 50 TB from a pool that only has 64 left. The other supplier receives 14 |
| **Vulnerable contract** | `Pool.withdrawSimple` |
| **Attacker EOA** | `0x4181700000000000000000000000000000000001` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Withdrawal value is `shares * liquidityIndex` and the index ignores bad debt |

## TL;DR

Two suppliers each hold 50 shares. A liquidation leaves 64 TB in the pool instead of 100. `withdrawSimple` still quotes `shares * liquidityIndex` with the index at 1.0, so the first supplier takes 50 and the second can take only the remaining 14. A socialized index of 0.64 pays 32 to each.

## Background

Sherlock's June 2024 ZeroLend One contest, issue 275, reported by Nihavent and others. The pool's `SupplyLogic` withdrawal uses the liquidity index and does not write the unpaid borrow back into every supplier's claim.

## The vulnerable code

```solidity
uint256 shares = aToken[asset][to];
// @> VULN: assets are shares * liquidityIndex, which still prices deposits as if the bad debt did not exist
uint256 maxAssets = shares * liquidityIndex[asset] / RAY;
require(amount <= maxAssets, "max");
```

`RAY` is `1e27` and the index is still `1e27`, so 50 shares quote 50 TB while the contract holds 64.

## Root cause

Bad debt reduces cash and does not reduce `liquidityIndex`. The first withdrawal is paid at the pre-loss rate.

## Preconditions

- Two suppliers have equal 50-share claims.
- Pool cash is 64 TB, the amount repaid in the bad-debt liquidation from the report.

## Attack walkthrough

1. The early supplier withdraws 50. The max check passes because the index is still 1.
2. The transfer sends 50. 14 TB remains.
3. A withdrawal of 50 for the late supplier reverts on cash. A withdrawal of 14 succeeds.
4. Balances are 50 and 14. The fixed pool sets the index to `64/100` and both receive 32.

## Diagrams

```mermaid
flowchart TD
    A["Pool cash is 64 after bad debt"] --> B["Both suppliers still have 50 shares"]
    B --> C["VULN quotes 50 from the old index"]
    C --> D["Early supplier receives 50"]
    D --> E["Late supplier can take only 14"]
    E --> F["The loss sits on the last withdrawer"]
```

## Fix

**Rebase the liquidity index to cash over total shares before quoting a withdrawal.** `withdrawSimple` lowers `liquidityIndex` to `cash * RAY / totalShares` when that is below the stored index, then quotes and burns shares at the new index. Existing storage stays in place. `totalShares` is an internal mapping appended after `aToken`, and the external signatures of `setIndex`, `setSupply`, and `withdrawSimple` stay the same. `PoolFixed` is unchanged.

```diff
     mapping(address => mapping(address => uint256)) public aToken;
+    // Appended. The model books shares in setSupply, which is this pool's supply path.
+    mapping(address => uint256) internal totalShares;

     function setSupply(address asset, address user, uint256 shares) external {
+        uint256 prev = aToken[asset][user];
+        totalShares[asset] = totalShares[asset] + shares - prev;
         aToken[asset][user] = shares;
     }

     function withdrawSimple(address asset, address to, uint256 amount) external returns (uint256) {
         uint256 shares = aToken[asset][to];
-        // @> VULN: assets are shares * liquidityIndex, which still prices deposits as if the bad debt did not exist
-        uint256 maxAssets = shares * liquidityIndex[asset] / RAY;
+        uint256 supply = totalShares[asset];
+        uint256 index = liquidityIndex[asset];
+        if (supply != 0) {
+            uint256 backed = token.balanceOf(address(this)) * RAY / supply;
+            // FIX: cash below shares * index is the unpaid borrow. Rebase the index so every supplier is quoted the same fraction.
+            if (backed < index) liquidityIndex[asset] = index = backed;
+        }
+        uint256 maxAssets = shares * index / RAY;
         require(amount <= maxAssets, "max");
         require(token.balanceOf(address(this)) >= amount, "cash");
-        uint256 burned = amount * RAY / liquidityIndex[asset];
+        uint256 burned = amount * RAY / index;
         aToken[asset][to] = shares - burned;
+        totalShares[asset] = supply - burned;
         require(token.transfer(to, amount), "pay");
         return amount;
     }
```

**Why it stops the exploit.** `run()` still asks for 50 TB. Cash is 64 TB and total shares are 100, so the index becomes `0.64e27` and 50 shares quote 32 TB. `require(amount <= maxAssets)` reverts with `max` before the transfer. The pool still holds 64 TB, both share balances stay 50, and both supplier TB balances stay 0. Withdrawing 32 TB for each supplier pays 32 and 32, stores the index at `0.64e27`, and burns both share balances. A pool that holds 100 TB still pays 50 TB to each supplier at index `1e27`.

**Provenance.** This is the mitigation on Sherlock issue 275: socialise the loss among all depositors ([issue 275](https://github.com/sherlock-audit/2024-06-new-scope-judging/issues/275)). The issue is labeled Will Fix. The issue thread and the contest snapshot link no fix commit. Duplicate 424, the same finding, says to clear the unpaid debt and rebase `liquidityIndex` ([issue 424](https://github.com/sherlock-audit/2024-06-new-scope-judging/issues/424)). The reduced pool books the post-debt state directly, 64 TB of cash against 100 shares at index 1, so the rebase runs inside `withdrawSimple`. `setSupply` maintains `totalShares` because that is how the model books shares. ZeroLend's later Safety Pool pull request ([core-contracts#6](https://github.com/zerolend/core-contracts/pull/6)) stakes assets to cover shortfalls on the main lending codebase. The change here is the index rebase from issue 275.

**Verified with Foundry.** The patched copy is
[patch/src/test/41817-h-7-when-bad-debt-is-accumulated-the-loss-is-not-shared-amon.sol](patch/src/test/41817-h-7-when-bad-debt-is-accumulated-the-loss-is-not-shared-amon.sol).
[test/41817-h-7-when-bad-debt-is-accumulated-the-loss-is-not-shared-amon_patch.sol](test/41817-h-7-when-bad-debt-is-accumulated-the-loss-is-not-shared-amon_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_early_withdrawer_takes_the_unsocialized_share` (control, original code) | PASS: early supplier receives 50 TB, 14 TB remains, late supplier receives 14 TB |
| `test_control_socialized_index_splits_the_remaining_cash` (control, original `PoolFixed`) | PASS: index set to 64/100, each supplier receives 32 TB |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `max`; pool keeps 64 TB; both share balances stay 50 |
| `test_patched_suppliersSplitTheShortfall` (fair withdrawals) | PASS: 50 TB reverts; each supplier withdraws 32 TB; index becomes `0.64e27`; both share balances burn to 0 |
| `test_patched_fullyBackedWithdrawalPaysInFull` (no shortfall) | PASS: 100 TB of cash pays 50 TB to each supplier and the index stays `1e27` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed pool. "Go to the fix" stops on the line that rewrites `liquidityIndex` to cash over total shares; the 50 TB withdrawal then reverts with `max`.
