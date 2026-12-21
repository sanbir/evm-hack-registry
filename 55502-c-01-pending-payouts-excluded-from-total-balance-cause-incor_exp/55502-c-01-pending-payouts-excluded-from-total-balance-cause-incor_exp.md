# Coinflip — a withdrawal prices shares on a balance that still owes a payout

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55502-c-01-pending-payouts-excluded-from-total-balance-cause-incor.md -->
<!-- date: 2025-02 -->

## Key info

| | |
|---|---|
| **Protocol** | Coinflip |
| **Finding** | Pashov C-01, AuditVault 55502 |
| **Vulnerable code** | `Staking.totalAssets` |
| **Harm** | The staker withdraws 1100. Fair, after the 200 pending payout, is 900. The withdrawal is 200 too high and the pool is emptied. |
| **Chain** | local synthetic |

## TL;DR

A finished game owes the winner 200. The token transfer returns false, so `pendingPayouts[token][recipient] += amount` and the 200 stays in the contract. `totalAssets` is still `token.balanceOf(address(this))`. The staker's 1000 shares are priced against 1100 instead of 900 and the withdrawal pays 1100. Nothing is left for the winner. Subtracting `pendingTotal` prices the same shares at 900 and leaves 200 in the pool.

## The vulnerable code

```solidity
if (!callSucceeded) {
    pendingPayouts[tokenAddr][recipient] += amount;
    pendingTotal += amount;
    return false;
}

function totalAssets() public virtual returns (uint256) {
    // @> VULN: pending payouts sit in the token balance and are still counted as staker equity.
    cachedAssets = token.balanceOf(address(this));
    return cachedAssets;
}
```

The report's failed-payout line is `pendingPayouts[token][recipient] += amount`. The share math then uses the raw balance in `totalOwed`, `finalizeStake`, and `finalizeUnstake`. This reduction shows that pricing on `withdraw`.

```diff
- cachedAssets = token.balanceOf(address(this));
+ cachedAssets = token.balanceOf(address(this)) - pendingTotal;
```

## Root cause

A failed payout is a liability that still sits in the token balance. Counting the whole balance as staker equity treats the winner's 200 as if the stakers had earned it. The share price is high by that amount, and the first full withdrawal takes it.

## Preconditions

The pool holds 1100: 1000 staked and 100 of bet inflow. The staker has all 1000 shares. The winner's 200 transfer returns false. No time passes. The numbers match the report's worked example, scaled to one staker so the whole excess is visible: apparent assets 1100, fair assets 900, difference 200.

## Attack walkthrough

1. `transferPayout` sends 200 to the winner. The token returns false. The 200 remains in the contract.
2. `pendingTotal` and `pendingPayouts` both record 200.
3. The staker withdraws 1000 shares.
4. `totalAssets` caches `balanceOf`, which is 1100.
5. `out = 1100 * 1000 / 1000`. The contract transfers 1100. Its balance is 0.
6. Fair assets are `1100 - 200 = 900`. The withdrawal is 200 above fair.

The control `totalAssets` subtracts `pendingTotal` before the division. The same withdrawal pays 900 and leaves 200 in the pool for the winner.

## Diagrams

```mermaid
flowchart TD
    A["Pool holds 1100 and owes the winner 200"] --> B["Payout transfer returns false"]
    B --> C["pendingPayouts and pendingTotal record 200"]
    C --> D["totalAssets reads the raw balance of 1100"]
    D --> E["1000 shares withdraw 1100"]
    E --> F["Pool is empty and the winner is unpaid"]
    F --> G["Control subtracts 200 and pays 900"]
```

## Impact

The staker receives 1100 instead of 900 and the winner's 200 is no longer in the contract. Every later share is priced on whatever is left, which here is zero. The fixed pricing pays 900 and keeps 200 escrowed for the pending payout.

## Remediation

Track `pendingTotal` per token and subtract it in every balance used for share pricing and for solvency checks: `totalAssets`, stake finalization, and unstake finalization.

## Fix

**Subtract pending payouts from the token balance used as total assets.** `totalAssets` now returns `token.balanceOf(address(this)) - pendingTotal`. Storage layout and the external interface are unchanged. This reduced `Staking` already tracks `pendingTotal`; the change is the subtraction Pashov asked for in every balance used for share pricing.

```diff
     function totalAssets() public virtual returns (uint256) {
-        // @> VULN: pending payouts sit in the token balance and are still counted as staker equity.
-        cachedAssets = token.balanceOf(address(this));
+        // FIX: pending payouts sit in the token balance and must not count as staker equity.
+        cachedAssets = token.balanceOf(address(this)) - pendingTotal;
         return cachedAssets;
     }
```

**Why it stops the exploit.** After the failed 200 payout the pool still holds 1100 and `pendingTotal` is 200. The patched `totalAssets` returns 900, so `withdraw` pays `900 * 1000 / 1000 = 900` and leaves 200 in the contract. The run then hits `require(out == 1100, "withdrew 1100")` and reverts, so the staker's balance stays 0 and the pool keeps 1100.

**Provenance.** Pashov C-01 recommends introducing a total pending-payout tracker and subtracting pending payouts from every balance used for share calculations ([report](https://github.com/pashov/audits/blob/master/team/md/Coinflip-security-review_2025-02-19.md)). The report marks C-01 Resolved and lists fixes-review commit `6e7bb0621911f07939ec0aeacacd6ac9b76190b4` of `play-turbo/coinflip-contracts`, but that repository is not public, so the shipped diff could not be checked. This patch applies the recommendation to the reduced model's only share-pricing balance.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/55502-c-01-pending-payouts-excluded-from-total-balance-cause-incor.sol](patch/src/test/55502-c-01-pending-payouts-excluded-from-total-balance-cause-incor.sol); [test/55502-c-01-pending-payouts-excluded-from-total-balance-cause-incor_patch.sol](test/55502-c-01-pending-payouts-excluded-from-total-balance-cause-incor_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_withdraws_200_too_much` (control, original code) | PASS: staker took 1100; 200 still owed to the winner |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `withdrew 1100`; after rollback the pool still holds 1100. Replaying the same steps pays 900 and leaves 200 |
| `test_patched_withdrawPaysFairShare` (functionality) | PASS: failed payout then withdraw pays 900; a successful payout still pays the winner 200 and the staker 900; a withdraw with no pending payout pays 1000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on `totalAssets` subtracting `pendingTotal`.

## How to reproduce

```bash
cd 55502-c-01-pending-payouts-excluded-from-total-balance-cause-incor_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55502-c-01-pending-payouts-excluded-from-total-balance-cause-incor.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Coinflip-security-review_2025-02-19.md
- Reduced from the `Staking.transferPayout` and balance-of-self accounting quoted in that review.
