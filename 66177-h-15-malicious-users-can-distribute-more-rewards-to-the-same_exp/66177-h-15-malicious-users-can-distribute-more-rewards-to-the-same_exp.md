# Regnum Aurum: the same gauge is paid twice in one reward cycle

> **Vulnerability classes:** `vuln/logic/reward-calculation` · `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66177-h-15-malicious-users-can-distribute-more-rewards-to-the-same.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Gauge A receives 75 of a 100 RAAC cycle. Gauge B is left with 25 |
| **Vulnerable contract** | `GaugeRewardsDistributor.distributeRewards` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Clearing `pendingAllocations` makes the next call allocate the gauge again |

## TL;DR

A cycle snapshots 100 RAAC across two gauges, 50 each. Paying gauge A sets its pending claim to 0 but does not consume `distributionCycleBalance`. The next `distributeRewards` for A sees a zero claim and a live cycle balance, recalculates, and pays A another 25 from what was left for B. A ends at 75. B, paid afterwards, gets 25.

## The vulnerable code

```solidity
if (gaugeShare == 0 && distributionCycleBalance[token] > 0) { // @> VULN
    // gauge already in the cycle is not a reason to skip
    _recalculateAllocations(token);
    gaugeShare = pendingAllocations[token][gauge];
}
// later, after a successful pay
pendingAllocations[token][gauge] = 0; // @> VULN
```

The report's fix is to refuse a second distribution to a gauge already paid in the cycle.

## Root cause

`_distributeRewardToGauge` zeros the gauge's pending amount so it cannot be paid twice. `_checkAndAddGaugeToCycle` treats that zero, while `distributionCycleBalance` is still positive, as "this gauge has not been allocated yet" and calls `_recalculateAllocations`. The recalculation overwrites every gauge's claim from the tokens still held, including gauges that were already paid.

## Preconditions

- Two gauges are registered before the cycle starts.
- The distributor holds 100 RAAC. The snapshot splits it 50 and 50.
- Anyone may call `distributeRewards`. No role is required.

## Attack walkthrough

1. The first call starts the cycle and pays A its 50. Pending A becomes 0. Pending B is still 50. The contract still holds 50.
2. The second call for A hits `gaugeShare == 0 && distributionCycleBalance > 0`.
3. Recalculation sets both claims to 25, half of the remaining balance. A is paid 25 more.
4. B's later call pays the rewritten 25. A holds 75. B holds 25.

## Diagrams

```mermaid
flowchart TD
    A["Cycle snapshots 100 RAAC as 50 and 50"] --> B["First pay sends 50 to gauge A and zeros its claim"]
    B --> C["VULN zero claim plus a live cycle balance reallocates"]
    C --> D["Remaining 50 is split again"]
    D --> E["Gauge A is paid another 25 and holds 75"]
    E --> F["Gauge B is left with 25"]
```

## Impact

A caller can move another gauge's unsent rewards onto a gauge of their choice inside the same cycle. Here that is 25 RAAC, a quarter of the cycle, taken from gauge B. The fair split of this cycle was 50 and 50.

## Fix

**Never allocate the cycle's rewards again to a gauge already paid in that cycle.**
`_distributeRewardToGauge` now records the cycle in which it paid a gauge (`paidCycleEnd`, a new
mapping appended after the last state variable), and `_recalculateAllocations` skips paid gauges
and divides what is left only among the unpaid ones. No existing variable moves and the existing
function signatures are unchanged; the only addition is the public `paidCycleEnd` getter.

```diff
     mapping(address => bool) public isGauge;
+    mapping(address => mapping(address => uint256)) public paidCycleEnd; // FIX: token => gauge => end of the cycle in which the gauge was last paid
```

```diff
     function _recalculateAllocations(address token) internal {
         uint256 count = activeCycleGaugeCount[token];
         if (count == 0) return;
         uint256 balance = RewardToken(token).balanceOf(address(this));
-        uint256 share = balance / count;
+        uint256 unpaid = 0;
         for (uint256 i = 0; i < count; i++) {
-            pendingAllocations[token][activeCycleGauges[token][i]] = share;
+            if (paidCycleEnd[token][activeCycleGauges[token][i]] != currentCycleEnd[token]) unpaid++; // FIX: count only gauges not yet paid this cycle
         }
+        if (unpaid == 0) return;
+        uint256 share = balance / unpaid; // FIX: what is left is split among the unpaid gauges only
+        for (uint256 i = 0; i < count; i++) {
+            address g = activeCycleGauges[token][i];
+            if (paidCycleEnd[token][g] == currentCycleEnd[token]) continue; // FIX: a gauge paid this cycle is never allocated again
+            pendingAllocations[token][g] = share;
+        }
     }
 
     function _distributeRewardToGauge(address gauge, address token, uint256 gaugeShare) internal {
         if (gaugeShare > 0) {
-            pendingAllocations[token][gauge] = 0; // @> VULN: zeroing the claim is what makes the next call take the branch above.
+            pendingAllocations[token][gauge] = 0;
+            paidCycleEnd[token][gauge] = currentCycleEnd[token]; // FIX: record that the gauge was paid in this cycle
             RewardToken(token).transfer(gauge, gaugeShare);
```

**Why it stops the exploit.** The repeat `distributeRewards` for gauge A still sees a zero claim
and a live cycle balance, so the recalculation still runs. It now skips A, which was paid in this
cycle, and gives the remaining 50 RAAC to the only unpaid gauge, B. A's claim stays 0, so the
repeat call pays nothing. B is then paid its full 50, the distributor ends empty, and the PoC's
`require(balanceOf(gaugeA) == 75 ether)` reverts with `A got 75`. Skipping paid gauges is not
enough on its own: dividing by all gauges would still cut B's claim to 25 and leave 25 stuck, so
the divisor counts only unpaid gauges.

**Provenance.** Pashov Audit Group's H-15 recommends to "prevent re-distribution for the same
gauge" and gives no code. The report link no longer resolves in `pashov/audits`, the later Regnum
Aurum reviews there do not cover `GaugeRewardsDistributor`, and the protocol's repository is
private, so no fix commit could be checked. The implementation (a paid-in-cycle marker plus a
recalculation that skips paid gauges) is ours.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66177-h-15-malicious-users-can-distribute-more-rewards-to-the-same.sol](patch/src/test/66177-h-15-malicious-users-can-distribute-more-rewards-to-the-same.sol);
[test/66177-h-15-malicious-users-can-distribute-more-rewards-to-the-same_patch.sol](test/66177-h-15-malicious-users-can-distribute-more-rewards-to-the-same_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_same_gauge_is_paid_twice_in_one_cycle` (control, original code) | PASS: gauge A holds 75 RAAC, gauge B 25 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `A got 75`; replaying its calls leaves A with 50, B with 50, the distributor empty |
| `test_patched_eachGaugePaidOncePerCycle` (functionality) | PASS: 100 RAAC paid 50 / 50, a repeat call pays nothing, the next cycle pays 30 / 30 of 60 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed distributor. "Go to the fix" stops on the recalculation loop
skipping gauge A during the repeat call.

## How to reproduce

```bash
cd 66177-h-15-malicious-users-can-distribute-more-rewards-to-the-same_exp
forge test -vv
```

`test_same_gauge_is_paid_twice_in_one_cycle` asserts gauge A holds 75 RAAC and gauge B holds 25.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66177-h-15-malicious-users-can-distribute-more-rewards-to-the-same.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
