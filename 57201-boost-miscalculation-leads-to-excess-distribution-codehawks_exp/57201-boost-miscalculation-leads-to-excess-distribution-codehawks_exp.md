# RAAC BaseGauge: every staker earns the gauge weight, so a 2000 stake is paid 588.235 of a 1000 reward

> **Vulnerability classes:** `vuln/logic/reward-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57201-boost-miscalculation-leads-to-excess-distribution-codehawks.md -->
<!-- date: 2025-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 588.235 reward tokens paid to a 2000 stake. Fair share is 117.647. The whale cannot be paid in full |
| **Vulnerable contract** | `BaseGauge._getBaseWeight` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Base weight is the gauge weight for every account, and a zero ve balance keeps boost at 1e18 |

## TL;DR

`_getBaseWeight` returns `getGaugeWeight(address(this))` and ignores the account. The gauge weight is 10000 ether. ve balances are 0, so `calculateBoost` returns the 1e18 minimum and the boosted weight stays 10000 ether. Stakes of 10000, 5000, and 2000 therefore each earn 588.235 tokens from a 1000 token notification. The 2000-token staker claims that slice. What remains is less than the whale is owed. Weighting by stake pays 117.647 and leaves the rest in the gauge.

## Background

Codehawks contest on the Cyfrin RAAC contracts, February 2025, reported by kkk. `BaseGauge._getBaseWeight` reads the gauge controller weight instead of the account's stake. The published test stakes 10000, 5000, and 2000, notifies 1000, and shows each account earning the same amount, with the sum above the notified reward.

## The vulnerable code

```solidity
function _getBaseWeight(address account) internal view virtual returns (uint256) {
    // @> VULN: base weight is the gauge weight, not account's stake, so every staker is weighted the same
    return IGaugeController(controller).getGaugeWeight(address(this));
}
```

`_applyBoost` multiplies that weight by `calculateBoost`. With `veBalance == 0` the boost is `1e18`, so the product is the gauge weight again. `earned` is `weight * rewardPerToken / 1e18`, and `rewardPerToken` was computed from the sum of stakes.

## Root cause

The per-account weight does not read `stakeOf[account]`. Reward-per-token is still divided by total stake, so each equal weight is a large fraction of the notified amount and the sum of `earned` exceeds the balance.

## Preconditions

- Gauge weight is 10000 ether. Notified reward is 1000 tokens. Total stake is 17000.
- No account holds ve tokens, so every boost is the minimum.
- The caller has staked 2000. A whale has staked 10000. A third account has staked 5000.

## Attack walkthrough

1. `earned` for the 2000 stake calls `_getBaseWeight` and receives 10000 ether.
2. `calculateBoost` returns 1e18. The boosted weight is still 10000 ether.
3. `earned` is 588.235 tokens. The whale's `earned` is the same number.
4. `claim` transfers 588.235 tokens.
5. The gauge's remaining balance is below the whale's earned value.
6. The control returns `stakeOf[account]` as the weight. The same 2000 stake is paid 117.647, and the whale's earned value stays larger.

## Diagrams

```mermaid
flowchart TD
    A["Stakes are 10000, 5000, and 2000 against a 1000 reward"] --> B["VULN: base weight is the 10000 gauge weight for every account"]
    B --> C["Zero ve balance keeps boost at 1e18"]
    C --> D["Each staker earns 588.235 tokens"]
    D --> E["The 2000 stake claims 588.235"]
    E --> F["The leftover cannot pay the whale"]
```

## Fix

**Weight each staker by their own stake, not the gauge weight.** `_getBaseWeight(account)` returns
`stakeOf[account]` instead of the controller's `getGaugeWeight(address(this))`. Nothing else
changes: the boost path, the storage layout and the interface are the same.

```diff
     function _getBaseWeight(address account) internal view virtual returns (uint256) {
-        // @> VULN: base weight is the gauge weight, not account's stake, so every staker is weighted the same
-        return IGaugeController(controller).getGaugeWeight(address(this));
+        // FIX: the base weight is the account's own stake, the unit rewardPerToken is divided by
+        return stakeOf[account];
     }
```

**Why it stops the exploit.** `rewardPerToken` is the 1000 reward divided by the 17000 total
stake, so it has to be multiplied by a stake. With the fix the 2000 stake earns 117.647 tokens and
the whale's 10000 stake earns 588.235, five times as much. The attack's `require(mine == whaleEarned)`
check fails and `run()` reverts with `equal weights` before any claim: the gauge keeps all 1000
reward tokens. Paid out honestly, the three stakes receive 117.647 + 294.118 + 588.235, which fits
inside the 1000 (the vulnerable gauge would owe about 1764.7).

**Provenance.** The finding recommends basing the weight on the account's stake
([AuditVault #57201](https://github.com/Auditware/AuditVault/blob/main/findings/57201-boost-miscalculation-leads-to-excess-distribution-codehawks.md)).
Its sample code returns `userStake * gaugeWeight`, which is mis-scaled: `rewardPerToken` is per
unit of stake, so multiplying the stake by a 10000 ether gauge weight would overpay by that
factor. The patch implements the intent, the stake alone, which is also what the PoC's
`BaseGaugeFixed` control does. The second recommendation, capping `earned` at the period's
undistributed emission, is a safety net with no state to read in this model and is left out. No
RAAC fix commit for this finding was found.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57201-boost-miscalculation-leads-to-excess-distribution-codehawks.sol](patch/src/test/57201-boost-miscalculation-leads-to-excess-distribution-codehawks.sol);
[test/57201-boost-miscalculation-leads-to-excess-distribution-codehawks_patch.sol](test/57201-boost-miscalculation-leads-to-excess-distribution-codehawks_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_small_stake_earns_the_gauge_weight` (control, original code) | PASS: the 2000 stake is paid 588.235, the whale is left short |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: earned is 117.647 vs the whale's 588.235; `run()` reverts with `equal weights`; the gauge keeps 1000, the staker gets 0 |
| `test_patched_payoutsFollowStakeAndFitTheReward` (functionality) | PASS: the three stakers claim 117.647, 294.118 and 588.235; the total fits in the 1000 reward |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed gauge. "Go to the fix" stops on `_getBaseWeight` returning the
staker's 2000 instead of the 10000 gauge weight.
