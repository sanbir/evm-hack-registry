# Beraji KO: nested `updateReward` makes a full claim pay 0 instead of 1600

> **Vulnerability classes:** vuln/dos/gas-limit · vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49514-h-02-users-might-not-be-able-to-fully-claim-shieldify-none-b.md -->
<!-- date: 2025-03 -->

## Key info

| | |
|---|---|
| **Protocol** | Beraji KO |
| **Finding** | Shieldify H-02, AuditVault 49514 |
| **Vulnerable code** | `StakingKo._claimReward` modifier `updateReward` |
| **Harm** | Four locks and four rewards owe 1600. The nested claim cannot finish in 250000 gas, so the user is paid 0 and 1600 stays. The control pays 1600 in the same budget |
| **Chain** | local synthetic |

## TL;DR

`fullyClaimReward` loops every lock and every reward and calls `_claimReward`. `_claimReward` is also marked `updateReward`, and that modifier loops every lock and every reward again. With 4 and 4 that is 16 outer calls, each walking 16 cells. A 250000 gas stipend reverts the nested claim. `paid` stays 0. The fair total is 1600, and that 1600 stays in the contract. The same stipend on a claim without the modifier pays 1600.

## The vulnerable code

```solidity
modifier updateReward() {
    uint256 n = COUNT;
    for (uint256 i; i < n; i++) {
        for (uint256 j; j < n; j++) {
            // @> VULN: updateReward walks every lock and reward again inside each _claimReward
            scratch = uint256(keccak256(abi.encode(scratch, i, j)));
        }
    }
    _;
}

function _claimReward(uint256 lockId, uint256 rewardId) internal updateReward {
```

The fix removes `updateReward` from `_claimReward`. `fullyClaimReward` already walks the cells.

## Root cause

The modifier and the outer loop cover the same set. Every cell of the full claim pays for a full pass over the set. Gas grows with the square of locks times rewards, which is the report's 50 by 50 shape. This reduction uses 4 by 4 so the gap fits in one call: the nested claim needs about 328000 gas and the flat claim about 192000.

## Preconditions

`COUNT` is 4. Each cell owes 100. The reward contract holds 1600. The claim is forwarded with a 250000 gas stipend. `run()` does not warp.

## Attack walkthrough

1. Mint 1600 into the nested staking contract and 1600 into the control.
2. Call `fullyClaimReward` with 250000 gas. The nested `updateReward` does not finish. The call reverts. Paid is 0. The 1600 is still there.
3. Call the control `fullyClaimReward` with the same 250000 gas. It pays 1600.

## Diagrams

```mermaid
flowchart TD
    A["16 cells owe 100 each, fair claim is 1600"] --> B["fullyClaimReward calls _claimReward per cell"]
    B --> C["VULN: each call runs updateReward over all 16 cells"]
    C --> D["250000 gas is not enough, so the claim reverts"]
    D --> E["User is paid 0 and 1600 stays"]
    E --> F["Control has no nested modifier"]
    F --> G["Same gas budget pays the user 1600"]
```

## Impact

The user is paid 0. The fair claim is 1600. The unpaid rewards stay in the staking contract. The control pays the user 1600.

## Fix

**Run updateReward once per full claim, not once per lock and reward.** `_claimReward` loses the
`updateReward` modifier and `fullyClaimReward` gains it, so the bookkeeping pass over all locks and
rewards runs once per claim. The modifier body, the storage layout and the external interface are
unchanged; the PoC's control `StakingKoFixed` is left as it was.

```diff
-    function _claimReward(uint256 lockId, uint256 rewardId) internal updateReward {
+    function _claimReward(uint256 lockId, uint256 rewardId) internal { // FIX: no updateReward per cell
         uint256 rwAmount = owed[lockId][rewardId];
         if (rwAmount != 0) {
             owed[lockId][rewardId] = 0;
@@
-    function fullyClaimReward() external {
+    function fullyClaimReward() external updateReward { // FIX: one updateReward pass per claim
         uint256 n = COUNT;
         for (uint256 i; i < n; i++) {
             for (uint256 j; j < n; j++) {
```

**Why it stops the exploit.** The harm is the nested walk: 16 `_claimReward` calls, each running
`updateReward` over all 16 cells, cannot finish inside the 250000 gas stipend, so the claim
reverts and pays 0 of the 1600 owed. With the fix the claim does 16 hash steps once, then pays the
16 cells; it uses about 225700 gas measured from the caller and pays the full 1600, leaving 0 in
the staking contract. The run's own check that the nested claim paid less than 1600
(`require(paidBuggy < FAIR)`) then reverts with `nested claim paid the fair amount`, and the whole
run is rolled back.

**Provenance.** Shieldify's recommendation for H-02 in the
[Beraji KO review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Beraji-KO-Security-Review.md):
remove `updateReward()` from `_claimReward()`. The team marked it Fixed, but the report has no
fixes-review commit and the `Beraji-Labs/staking-ko` repository is not public, so the shipped code
could not be checked. In the reviewed contract `fullyClaimReward()` already carries
`updateReward()` (the report's L-01 lists it), so after the removal one pass per claim remains.
This reduction's `fullyClaimReward()` had no modifier, so the patch moves it there instead of only
deleting it; that keeps the bookkeeping pass the real contract runs.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49514-h-02-users-might-not-be-able-to-fully-claim-shieldify-none-b.sol](patch/src/test/49514-h-02-users-might-not-be-able-to-fully-claim-shieldify-none-b.sol);
[test/49514-h-02-users-might-not-be-able-to-fully-claim-shieldify-none-b_patch.sol](test/49514-h-02-users-might-not-be-able-to-fully-claim-shieldify-none-b_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_nestedClaimPaysLessThanFair` (control, original code) | PASS: nested claim pays 0 of 1600, 1600 stays; the flat control pays 1600 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `nested claim paid the fair amount`; the same 250000 gas claim pays the user 1600 and leaves 0 in the contract (about 225700 gas) |
| `test_patched_updateRewardRunsOncePerClaim` (functionality) | PASS: `scratch` equals exactly one 16-step pass per claim; a second claim pays nothing more |
| `test_patched_sameBudgetAsControl` (functionality) | PASS: patched and control claims both finish in 250000 gas and pay 1600 each |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed contract. "Go to the fix" stops in `_claimReward`, which now reads the
first cell straight after the single `updateReward` pass.

## How to reproduce

```bash
cd 49514-h-02-users-might-not-be-able-to-fully-claim-shieldify-none-b_exp
forge test -vv
```

`run()` does not warp. The nested claim pays 0. The control pays 1600.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49514-h-02-users-might-not-be-able-to-fully-claim-shieldify-none-b.md
- Shieldify Beraji-KO review: https://github.com/shieldify-security/audits-portfolio-md/blob/main/Beraji-KO-Security-Review.md
- Reviewed tree: https://github.com/Beraji-Labs/staking-ko/blob/290103f27365cc419fe0a934feaf5f18e6e12d3a/contracts/StakingKo.sol
