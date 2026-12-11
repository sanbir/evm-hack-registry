# KittenSwap Voter — deactivating a gauge deletes claimable rewards

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/state-update · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58013-h-02-loss-of-claimable-rewards-upon-gauge-deactivation-pasho.md -->
<!-- date: 2025-05 -->

## Key info

| | |
|---|---|
| **Protocol** | KittenSwap |
| **Finding** | Pashov Audit Group H-02, AuditVault 58013 |
| **Vulnerable code** | `Voter.killGauge` |
| **Harm** | 1,000 rewards that were claimable become unclaimable; the claim pays 0 and the tokens stay in the Voter |
| **Chain** | local synthetic |

## TL;DR

A gauge with the full voting weight is notified 1,000 KITTEN. `updateFor` writes that 1,000 into `claimable`. `killGauge` then sets `claimable` to 0 and marks the gauge dead. The staker's claim returns 0. `reviveGauge` turns the gauge back on and does not restore the deleted amount. The 1,000 remains in the Voter with no claim path.

The control pays that claimable balance to the staker as part of deactivation. The staker receives 1,000 and the Voter balance goes to 0.

## The vulnerable code

```solidity
function killGauge(address _gauge) external {
    require(msg.sender == emergencyCouncil, "not emergency council");
    require(isAlive[_gauge], "gauge already dead");
    isAlive[_gauge] = false;
    // @> VULN: accrued claimable rewards are deleted.
    claimable[_gauge] = 0;
}
```

Accrual while the gauge is alive is the usual index share:

```solidity
uint _delta = _index - _supplyIndex;
if (_delta > 0) {
    uint _share = (uint(_supplied) * _delta) / 1e18;
    if (isAlive[_gauge]) {
        claimable[_gauge] += _share;
    }
}
```

`reviveGauge` only sets `isAlive` back to true. The warden's fix is to keep `claimable` recoverable, or to pay it out when the gauge is killed.

## Root cause

`claimable` is the only record of rewards already earned and not yet sent to the gauge. Zeroing it on deactivation throws that record away. The tokens were already transferred into the Voter by `notifyRewardAmount`, and nothing else is allowed to withdraw them. Revival does not replay the deleted accrual.

## Preconditions

The emergency council calls `killGauge` on a gauge that has a non-zero `claimable`. Here the gauge holds the entire `totalWeight`, so one notification of 1,000 accrues 1,000 before the kill. No epoch boundary and no time warp are required. The staker is not the caller of the kill.

## Attack walkthrough

1. The council notifies 1,000 KITTEN. `index` increases by `amount * 1e18 / totalWeight`.
2. `updateFor` sees a live gauge and sets `claimable` to 1,000.
3. `killGauge` passes the council check, sets `isAlive` false, and stores `claimable = 0`.
4. `claim` reads 0 and transfers nothing. The staker's balance stays 0.
5. `reviveGauge` sets `isAlive` true. `claimable` is still 0.
6. The Voter's token balance is still 1,000.

The control runs the same accrual, then on `killGauge` transfers the 1,000 to the staker before clearing the accounting. The staker's balance is 1,000 and the Voter's balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["Notify 1000 rewards into the Voter"] --> B["Live gauge accrues claimable of 1000"]
    B --> C["Emergency council calls killGauge"]
    C --> D["VULN: claimable is set to 0"]
    D --> E["Claim pays 0 to the staker"]
    E --> F["Revive turns the gauge back on"]
    F --> G["Claimable stays 0 and 1000 remains stuck"]
```

## Impact

Stakers of a deactivated gauge lose every reward that had accrued and not yet been claimed. In this distribution that is the full 1,000. Reviving the gauge does not give it back. The tokens sit in the Voter with `claimable` at 0, so a later claim still pays 0.

## Fix

**Return a killed gauge's claimable rewards to the minter instead of deleting them.** `killGauge`
reads `claimable` before clearing it and transfers that amount to the `minter`; `updateFor` sends
a dead gauge's share to the `minter` instead of skipping it. The PoC's Voter has no minter, so a
`minter` variable is appended after the last state variable and set to the deployer, the
distributor that notifies rewards. The existing functions and storage slots are unchanged; the
only addition to the interface is the public `minter` getter.

```diff
     mapping(address => uint256) public weights;
+    address public minter; // FIX: rewards of a killed gauge are returned here
 
     constructor(address _base) {
         base = _base;
         emergencyCouncil = msg.sender;
+        minter = msg.sender; // FIX: the deployer is the distributor that notifies rewards
     }
@@
             if (isAlive[_gauge]) {
                 claimable[_gauge] += _share;
+            } else {
+                RewardToken(base).transfer(minter, _share); // FIX: a dead gauge's share goes back to the minter
             }
@@
         isAlive[_gauge] = false;
-        // @> VULN: accrued claimable rewards are deleted. claim pays 0, and revive does not put them back.
+        uint256 _claimable = claimable[_gauge]; // FIX: keep the accrued amount before clearing it
         claimable[_gauge] = 0;
+        if (_claimable > 0) RewardToken(base).transfer(minter, _claimable); // FIX: return it to the minter, nothing stays stuck
     }
```

**Why it stops the exploit.** The harm is the 1,000 KITTEN left in the Voter with `claimable` at 0
and no path out. With the fix, `killGauge` transfers the cached 1,000 to the minter in the same
call that clears `claimable`. After the claim (which still pays 0: a killed gauge forfeits its
undistributed rewards) and the revive, the Voter's balance is 0, so the run's check that the
1,000 is still stuck (`require(stuck == REWARD)`) reverts with `rewards left the voter` and the
run is rolled back. Replaying the same steps without that check: the minter gets the 1,000 back
on the kill and the Voter holds 0. A share settled by `updateFor` after the kill also goes back to
the minter instead of staying in the Voter.

**Provenance.** Pashov recommended making `claimable` recoverable when the gauge is revived.
KittenSwap's fix commit for this report (bb528db in Kittenswap/contracts) is not public, but the
Voter Pashov reviewed next ([KittenSwap review 2025-06-12](https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-06-12.md),
commit 65c8bdd; M-02 and L-08 quote it) shows what shipped: `killGauge` caches `claimable`, zeroes
it and transfers it to the `minter`, and `_updateFor` transfers a dead gauge's share to the
`minter`. That is also Velodrome v2's `killGauge`. The patch applies that behaviour to the PoC's
Voter. The rewards are not paid to the gauge's stakers (unlike this PoC's control test, which pays
them on deactivation); they return to the minter to be emitted again. The same follow-up report
notes two remaining edge cases of this design: killing without settling the gauge first (L-08)
and reviving before the dead share is settled (L-10).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58013-h-02-loss-of-claimable-rewards-upon-gauge-deactivation-pasho.sol](patch/src/test/58013-h-02-loss-of-claimable-rewards-upon-gauge-deactivation-pasho.sol);
[test/58013-h-02-loss-of-claimable-rewards-upon-gauge-deactivation-pasho_patch.sol](test/58013-h-02-loss-of-claimable-rewards-upon-gauge-deactivation-pasho_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_kill_gauge_makes_1000_rewards_unclaimable` (control, original code) | PASS: claimable 1,000 then 0, claim pays 0, 1,000 stays in the Voter after the revive |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `rewards left the voter`; replayed, the kill returns 1,000 to the minter and the Voter holds 0 |
| `test_patched_liveGaugePaysAndDeadGaugeSharesReturn` (functionality) | PASS: two gauges split 600/400; the killed gauge's 400 returns to the minter on the kill and on a later `updateFor`; the live gauge keeps being paid; the revived gauge is paid 400 again; the Voter ends with 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed Voter. "Go to the fix" stops on the transfer that returns the 1,000 to
the minter.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/58013-h-02-loss-of-claimable-rewards-upon-gauge-deactivation-pasho.md
- Report: https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-05-07.md
- Reviewed tree: https://github.com/Kittenswap/contracts/commit/b191141c1efa9eda997c75460dab383db878e2b1 (`Voter.killGauge`)
