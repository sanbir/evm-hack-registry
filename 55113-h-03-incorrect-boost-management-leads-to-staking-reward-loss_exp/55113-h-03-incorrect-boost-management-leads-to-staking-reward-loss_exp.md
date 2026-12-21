# Roots: missing queueDropBoost strands staking rewards

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Roots-security-review_2025-02-09.md -->

## Root cause

Staker calls rewardCache.dropBoost(validator, toFulfill) without a preceding queueDropBoost, so the BGT dropBoostQueue is empty and BGT.dropBoost returns false: the boost is never dropped and the toFulfill reward is never freed. A staker's 1000e18 of expected rewards stays permanently stuck in the reward cache (silent staking-reward loss).

```solidity
        // Determine how much boosted reward must be dropped to fund the redemption,
        // then drop it (VERBATIM audited branch):
        if (toFulfill > 0) {
            rewardCache.dropBoost(validator, uint128(toFulfill)); // @> VULN (this line)
```

## Why it's exploitable here

Staker calls rewardCache.dropBoost(validator, toFulfill) without a preceding queueDropBoost, so the BGT dropBoostQueue is empty and BGT.dropBoost returns false: the boost is never dropped and the toFulfill reward is never freed. A staker's 1000e18 of expected rewards stays permanently stuck in the reward cache (silent staking-reward loss).

## Attack path

```mermaid
flowchart TD
  S0["dropBoost called without queueing"]
  S1["Same bug on validator switch"]
  S2["Old boost drop attempted"]
  S3["Old boost stays stuck too"]
  S4["Staker paid zero rewards"]
  H["Staker calls rewardCache.dropBoost(validator, toFulfill) wit"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3ce…`:

1. **L247** — dropBoost called without queueing: Root cause: dropBoost runs with no preceding queueDropBoost, so the BGT dropBoostQueue is empty and the drop silently returns false.
2. **L261** — Same bug on validator switch: The validator-switch path repeats the mistake — it drops the old boost without queueing it first.
3. **L266** — Old boost drop attempted: When switching validators the contract tries to drop the previously-boosted amount.
4. **L270** — Old boost stays stuck too: That drop also silently fails, so the old validator's boost is never released either.
5. **L277** — Staker paid zero rewards: Because the boost never drops, the toFulfill reward is never freed and the staker receives 0.
6. **L280** — Loss quantified at the sink probe: The 1000e18 of owed-but-stuck reward is recorded at the harm-probe sink address.
7. **L284** — 1000e18 reward permanently locked: The staker's full 1000e18 boosted reward stays locked in the BGT cache — a silent staking-reward loss.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 55113-h-03-incorrect-boost-management-leads-to-staking-reward-loss_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Queue the boost drop before Staker calls dropBoost.** `_redeemRewards` and `setValidator` call `rewardCache.queueDropBoost` and then `rewardCache.dropBoost`. The storage layout and the external interface are unchanged.

```diff
     function _redeemRewards(address user) internal {
         uint256 toFulfill = pendingRedemption[user];

-        // Determine how much boosted reward must be dropped to fund the redemption,
-        // then drop it (VERBATIM audited branch):
+        // Queue the amount before dropping it. BGT.dropBoost returns false when the queue is empty.
         if (toFulfill > 0) {
-            rewardCache.dropBoost(validator, uint128(toFulfill)); // @> VULN: dropBoost called without a preceding rewardCache.queueDropBoost -> dropBoostQueue is empty -> BGT.dropBoost returns false -> boost never dropped, toFulfill reward never freed (silent reward loss)
+            rewardCache.queueDropBoost(validator, uint128(toFulfill));
+            rewardCache.dropBoost(validator, uint128(toFulfill));
         }
```

```diff
     function setValidator(address _newValidator) external {
         address oldValidator = validator;
         uint256 boosted = rewardCache.boosts(address(this));
         if (boosted > 0) {
-            rewardCache.dropBoost(oldValidator, uint128(boosted)); // @> VULN: same missing-queue bug — drop silently fails, old boost stays stuck
+            rewardCache.queueDropBoost(oldValidator, uint128(boosted));
+            rewardCache.dropBoost(oldValidator, uint128(boosted));
         }
         validator = _newValidator;
     }
```

**Why it stops the exploit.** `run()` redeems 1000e18. `queueDropBoost` writes that amount into `dropBoostQueue` first, `dropBoostDelay` is 0, and `dropBoost` returns true. The user is paid 1000e18, so `require(userReceived == 0, "user unexpectedly received reward")` reverts. The revert rolls the run back: the sink holds 0 LOSS. A redeem that does not make that check pays the user 1000e18 and leaves the BGT cache at 0.

**Provenance.** This is the change recommended for H-03 in the [Pashov Audit Group Roots review (9 Feb 2025)](https://github.com/pashov/audits/blob/master/team/md/Roots-security-review_2025-02-09.md): call `rewardCache.queueDropBoost` before `dropBoost` in `_redeemRewards` and `setValidator`. No public fix commit was found. In this reproduction `dropBoostDelay` is 0, so the queue and the drop can happen in the same call and still pass BGT's time check.

**Verified with Foundry.** The patched copy is [patch/src/test/55113-h-03-incorrect-boost-management-leads-to-staking-reward-loss.sol](patch/src/test/55113-h-03-incorrect-boost-management-leads-to-staking-reward-loss.sol); [test/55113-h-03-incorrect-boost-management-leads-to-staking-reward-loss_patch.sol](test/55113-h-03-incorrect-boost-management-leads-to-staking-reward-loss_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_missingQueueDropBoost_losesStakingReward` (control, original code) | PASS: user received 0, boost stayed 1000e18, 1000e18 stuck in the cache, sink 1000e18 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `user unexpectedly received reward`; sink 0; a direct redeem pays 1000e18 and the cache is 0 |
| `test_patched_redeemPaysUserAndSwitchDropsBoost` (functionality) | PASS: a 400e18 redeem is paid, `setValidator` drops the remaining 600e18 onto the staker, and the cache is empty |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed code. "Go to the fix" stops on the `queueDropBoost` call in `_redeemRewards`.
