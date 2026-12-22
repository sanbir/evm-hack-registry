# Terplayer: A staker's legitimate withdraw() reverts on arithmetic underflow: ceiling-division delegat

> **Vulnerability classes:** vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62638-c-01-withdrawal-calculation-causes-underflow-locking-all-use.md -->

## Root cause

A staker's legitimate withdraw() reverts on arithmetic underflow: ceiling-division delegated shares over-count so totalDelegatedAmount exceeds amount and remainingAmount = amount - totalDelegatedAmount underflows (Panic 0x11), permanently locking the staked position (2 BVT blocked here) behind a reverting withdraw.

```solidity
            address user = users[i];
            uint256 delegatedAmount = delegatedStakes[msg.sender][user];
            if (delegatedAmount > 0) {
                uint256 withdrawAmount = (delegatedAmount * amount + stakes[msg.sender] - 1)  / stakes[msg.sender]; // @> ceiling division: every per-delegatee term rounds UP, so the sum overshoots `amount`
                if (withdrawAmount > 0) {
                    totalDelegatedAmount += withdrawAmount;
```

## Why it's exploitable here

A staker's legitimate withdraw() reverts on arithmetic underflow: ceiling-division delegated shares over-count so totalDelegatedAmount exceeds amount and remainingAmount = amount - totalDelegatedAmount underflows (Panic 0x11), permanently locking the staked position (2 BVT blocked here) behind a reverting withdraw.

## Attack path

```mermaid
flowchart TD
  S0["Delegated users list param"]
  S1["Enter delegated withdrawal"]
  S2["Init delegated-sum accumulator"]
  S3["Ceiling division over-counts share"]
  S4["Add non-zero shares to total"]
  H["A staker's legitimate withdraw() reverts on arithmetic underflow: ceil"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L87** — Delegated users list param: Setup: `dUsers` is the array of addresses the staker delegated to, iterated when splitting the withdrawal.
2. **L102** — Enter delegated withdrawal: `_delegateWithdraw` reclaims the staker's `amount` by portioning it back across each delegatee.
3. **L108** — Init delegated-sum accumulator: Starts `totalDelegatedAmount` at 0 to tally each delegatee's reclaimed share.
4. **L115** — Ceiling division over-counts share: Root-cause bug: the `+ stakes-1` ceiling division rounds every delegatee's `withdrawAmount` up, so the summed shares over-count the real `amount`.
5. **L116** — Add non-zero shares to total: Only non-zero `withdrawAmount` entries feed the running `totalDelegatedAmount`.
6. **L123** — Subtract inflated total — underflow: `amount - totalDelegatedAmount` underflows (Panic 0x11) because the rounded-up sum exceeds `amount`, reverting the whole withdraw.
7. **L138** — Staking token reference: Setup: `bvt` holds the MiniToken the vault stakes and would return on a successful withdraw.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62638-c-01-withdrawal-calculation-causes-underflow-locking-all-use_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A staker's legitimate withdraw() reverts on arithmetic underflow: ceiling-division delegated shares over-count so totalDelegatedAmount excee**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Floor each delegatee's share and pay the staker's own portion once, as the remainder.** In
`withdraw()` the delegation loop now skips the staker's own entry and computes each delegatee's
share with floor division instead of ceiling division. Two lines change; the remainder line, the
storage layout and the interface are as before.

```diff
         for (uint256 i = 0; i < users.length; i++) {
             address user = users[i];
             uint256 delegatedAmount = delegatedStakes[msg.sender][user];
-            if (delegatedAmount > 0) {
-                uint256 withdrawAmount = (delegatedAmount * amount + stakes[msg.sender] - 1)  / stakes[msg.sender]; // @> ceiling division: every per-delegatee term rounds UP, so the sum overshoots `amount`
+            if (delegatedAmount > 0 && user != msg.sender) { // FIX: skip the staker's own entry; their portion is paid once, as the remainder below
+                uint256 withdrawAmount = (delegatedAmount * amount) / stakes[msg.sender]; // FIX: floor division, so the per-delegatee terms sum to <= `amount`
                 if (withdrawAmount > 0) {
                     totalDelegatedAmount += withdrawAmount;
                     _delegateWithdraw(msg.sender, user, withdrawAmount);
```

**Why it stops the exploit.** The PoC withdraws 2 of 3 staked BVT, delegated 1/1/1 between the
staker, `USER_A` and `USER_B`. With ceiling division each of the three shares was
666666666666666667 wei, the total was 2e18 + 1, and `amount - totalDelegatedAmount` underflowed.
With the fix the staker's entry is skipped, `USER_A` and `USER_B` get 666666666666666666 each,
`totalDelegatedAmount` is 1333333333333333332, and the staker receives the remaining
666666666666666668 through the existing remainder line. The withdraw succeeds and pays out exactly
2e18. Floored shares of a stake whose delegations add up to at most `stakes[msg.sender]` can never
sum past `amount`, so the subtraction cannot underflow. The PoC's own check that the withdraw
reverted (`require(buggyReverted, ...)`) now fails, so `run()` reverts with
`buggy withdraw must revert (underflow)` and no LOCKED-BVT reaches the sink.

**Provenance.** Shieldify's recommendation for C-01
([report](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Terplayer-BVT-Staking%26Distribution-Security-Review.md)):
exclude the user from their own delegation list and handle their portion separately, and use
floor division with remainder assignment. The team marked C-01 fixed and the report names a
fixes-review commit (`3f5794019f643000f2b6d39e757eddb8aac6ef97`), but the
`batoshidao/berabtc-vault-token` repository returns 404, so the shipped code could not be checked.
The patch applies both parts of the recommendation to the two loop lines; the remainder
assignment is the existing `remainingAmount` line. The file's `BvtRewardVaultFixed` control
contract (floor division only) is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62638-c-01-withdrawal-calculation-causes-underflow-locking-all-use.sol](patch/src/test/62638-c-01-withdrawal-calculation-causes-underflow-locking-all-use.sol);
[test/62638-c-01-withdrawal-calculation-causes-underflow-locking-all-use_patch.sol](test/62638-c-01-withdrawal-calculation-causes-underflow-locking-all-use_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_withdrawUnderflow_locksStakedPosition` (control, original code) | PASS: the 2-BVT withdraw reverts, the vault keeps all 3 BVT, 2e18 LOCKED-BVT marked to the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `buggy withdraw must revert (underflow)`, no marker; the same withdraw called directly leaves the vault with 1e18 |
| `test_patched_partialWithdrawSplitsExactly` (functionality) | PASS: `USER_A` and `USER_B` get 666666666666666666 each, the staker 666666666666666668, exactly 2e18 in total |
| `test_patched_fullWithdrawReleasesWholeStake` (functionality) | PASS: withdrawing all 3 BVT empties the vault, 1 BVT to each party |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the floor-division share for `USER_A`.
