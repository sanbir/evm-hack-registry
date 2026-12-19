# Tapioca DAO — AaveStrategy rewards locked as unredeemable stkAAVE

> **Vulnerability classes:** vuln/frozen-funds · vuln/reward-accounting · vuln/direct-drain

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/27531-h-41-rewards-compounded-in-aavestrategy-are-unredeemable-cod.sol](test/27531-h-41-rewards-compounded-in-aavestrategy-are-unredeemable-cod.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/27531-h-41-rewards-compounded-in-aavestrategy-are-unredeemable-cod.md -->
<!-- date: 2023-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — claimed AAVE incentives auto-stake to stkAAVE and are never redeemed → permanent reward lock |
| **Protocol** | [Tapioca DAO](https://tapioca.xyz) |
| **Vulnerable code** | `AaveStrategy.compound` — missing `stakingRewardToken.redeem` |
| **Bug class** | Incomplete reward path / frozen funds |
| **Finding** | Code4rena — Tapioca, 2023-07 · #27531 · reporter **Ack** |
| **Report** | [code4rena.com/reports/2023-07-tapioca](https://code4rena.com/reports/2023-07-tapioca) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/27531-h-41-rewards-compounded-in-aavestrategy-are-unredeemable-cod.md) |
| **Status** | Confirmed (dup #243) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. AAVE incentivesController stakes claimed rewards into stkAAVE immediately.
2. `compound()` claims incentives but never calls `redeem`.
3. Strategy holds stkAAVE with zero free AAVE/WETH — rewards unusable.

## The vulnerable code

```solidity
function compound() external {
    incentivesController.claimRewards(...); // auto-stakes to stkAAVE
    // @> VULN: never calls stakingRewardToken.redeem()
}
```

**Fix:** after cooldown, `redeem` stkAAVE → swap free AAVE → re-deposit WETH.

## Root cause

Compounding was designed around free rewardToken balances; the incentives path delivers staked receipts instead.

## Attack walkthrough

1. Strategy accrues 500 AAVE claimable incentives.
2. `compound()` stakes them as 500 stkAAVE.
3. Free AAVE = 0, WETH compounded = 0; no strategy path unlocks stk.

## Diagrams

```mermaid
sequenceDiagram
  participant Strat as AaveStrategy
  participant IC as IncentivesController
  participant Stk as stkAAVE
  Strat->>IC: claimRewards
  IC->>Stk: stake to Strat
  Note over Strat: free AAVE = 0, no redeem call
```

## Impact

Yield intended for depositors is permanently stuck as staked receipt tokens.

## Taxonomy

- genome: frozen-funds, direct-drain, reward-accounting
- sector: governance, lending, staking, staking-pool, token
- severity: high
- platform: code4rena

## Fix

**Redeem claimed stkAAVE back to free AAVE.** After `claimRewards` stakes the incentive, `compound()` reads the strategy's stkAAVE balance and, when it is non-zero, calls `stakingRewardToken.redeem` so that balance comes back as free AAVE. Nothing else changes: the storage layout and the external interface stay as they are. This reduction has no cooldown, swapper, or lending-pool deposit, so the patch stops at redeem.

```diff
-    /// @dev Reduced compound: claims incentives (staked) + optional staking rewards.
-    ///      MISSING: stakingRewardToken.redeem(...) to free the staked AAVE.
+    /// @dev Reduced compound: claims incentives, then redeems stkAAVE to free AAVE.
+    ///      stakingRewardToken.redeem returns the staked reward to this strategy.
     function compound() external {
         address[] memory assets = new address[](0);
         // Claim AAVE incentives → auto-staked into stkAAVE for this strategy.
         incentivesController.claimRewards(assets, type(uint256).max, address(this));

-        // Claimed incentives sit as stkAAVE forever — unredeemable by the strategy.
-        // FIX: after cooldown, call stakingRewardToken.redeem(address(this), bal)
-        //      then swap free AAVE → wrappedNative and re-deposit.
-        // @> VULN: compound never calls stakingRewardToken.redeem() — stk balance stays locked.
-        uint256 lockedStk = stakingRewardToken.balanceOf(address(this));
-        lockedStk; // silence unused in pure path; balance proves rewards never leave stk
+        // Redeem the stkAAVE the claim just minted so the reward is free AAVE.
+        // FIX: stakingRewardToken.redeem is the call compound() was missing.
+        uint256 stkBal = stakingRewardToken.balanceOf(address(this));
+        if (stkBal != 0) {
+            stakingRewardToken.redeem(address(this), stkBal);
+        }
     }
```

**Why it stops the exploit.** `run()` still calls `compound()` with 500 AAVE of incentives pending. The claim still stakes those 500 units, then `redeem` burns the stkAAVE and leaves 500e18 free AAVE on the strategy, so `lockedStk` is 0. `require(lockedStk == REWARD)` reverts with `harm: rewards staked as stkAAVE` and the whole run rolls back: pending incentives stay 500e18, and the strategy's stkAAVE and free AAVE stay 0.

**Provenance.** This is the mitigation in Code4rena H-41 ([issue 943](https://github.com/code-423n4/2023-07-tapioca-findings/issues/943)): include a call to `redeem` in `compound()`. Tapioca confirmed the finding via [duplicate issue 243](https://github.com/code-423n4/2023-07-tapioca-findings/issues/243). No shipped fix commit was found. The mock `StakingRewardToken.redeem` has no cooldown window, so the call sits in the same `compound()` that claims. The file has no swap into WETH; free AAVE is the unlocked reward.

**Verified with Foundry.** The patched copy is
[patch/src/test/27531-h-41-rewards-compounded-in-aavestrategy-are-unredeemable-cod.sol](patch/src/test/27531-h-41-rewards-compounded-in-aavestrategy-are-unredeemable-cod.sol);
[test/27531-h-41-rewards-compounded-in-aavestrategy-are-unredeemable-cod_patch.sol](test/27531-h-41-rewards-compounded-in-aavestrategy-are-unredeemable-cod_patch.sol)
runs the same `Exploit` against it. The control is the PoC's own test.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_compound_locks_rewards_as_stk` (control, original code) | PASS: `lockedStk` is 500e18 and the strategy's free AAVE balance is 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `harm: rewards staked as stkAAVE`; pending stays 500e18; stkAAVE and free AAVE stay 0 |
| `test_patched_compoundRedeemsToFreeAave` (functionality) | PASS: `compound()` leaves 500e18 free AAVE and 0 stkAAVE; a later 25e18 incentive brings free AAVE to 525e18, still with 0 stkAAVE |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on `stakingRewardToken.redeem`, which turns the staked incentive into free AAVE.

## Sources

- [AuditVault finding #27531](https://github.com/Auditware/AuditVault/blob/main/findings/27531-h-41-rewards-compounded-in-aavestrategy-are-unredeemable-cod.md)
- [Code4rena report 2023-07-tapioca](https://code4rena.com/reports/2023-07-tapioca)
- Reduced from Tapioca AaveStrategy.compound + AAVE incentives stake path
