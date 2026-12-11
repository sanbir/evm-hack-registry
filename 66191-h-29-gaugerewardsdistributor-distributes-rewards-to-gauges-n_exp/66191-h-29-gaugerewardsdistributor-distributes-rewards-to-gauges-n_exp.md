# Regnum Aurum: rewards are sent to gauges that were never registered

> **Vulnerability classes:** `vuln/logic/reward-calculation` · `vuln/logic/missing-validation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66191-h-29-gaugerewardsdistributor-distributes-rewards-to-gauges-n.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A staker in an unregistered gauge claims 50 of 100 RWA. The registered gauge is left with 50 |
| **Vulnerable contract** | `GaugeRewardsDistributor.distributeRewards` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |

## TL;DR

`distributeRewards` copies every gauge from `gaugeController.getActiveGauges()` and pays each an equal share of the token balance. It never checks `gaugeRewardTokens[gauge][token]`, which is what `addGaugeRewardToken` sets. A gauge that is active but not registered for RWA still receives 50 of 100 RWA. Its staker claims that 50. The gauge that was actually registered is left with the other 50. The filtered control sends all 100 to the registered gauge and the stranger's claim returns 0.

## The vulnerable code

```solidity
for (uint256 i = 0; i < activeGauges.length; i++) {
    address gauge = activeGauges[i];
    activeCycleGauges[address(token)].push(gauge); // @> VULN: no gaugeRewardTokens[gauge][token] check
    count += 1;
    if (count >= MAX_ACTIVE_GAUGES) break;
    token.transfer(gauge, each);
    Gauge(gauge).accountReward(address(token), each);
}
```

The report's fix wraps the push in `if (gaugeRewardTokens[activeGauges[i]][token])`. `distributeRewardsFixed` does that, and it divides only by the eligible count so the registered gauge is not shorted.

## Root cause

"Active in the controller" is not "registered for this reward token". The loop treats them as the same set.

## Preconditions

- Two gauges are active. `addGaugeRewardToken` was called for one of them.
- The attacker can stake in the other gauge and can call `distributeRewards`. Both are permissionless in this reduction. The mis-allocation itself does not need an admin key. The admin already registered the intended gauge. The attacker only stakes and triggers distribution.

## Attack walkthrough

1. The unregistered gauge is added to the active list first, then the registered one.
2. Only the registered gauge opts into RWA.
3. The attacker stakes in the unregistered gauge.
4. The distributor holds 100 RWA and splits it in half.
5. The unregistered gauge is pushed into `activeCycleGauges` and credited 50.
6. The attacker claims 50. The registered gauge still holds 50.

## Diagrams

```mermaid
flowchart TD
    A["Two gauges are active. Only one is registered for RWA"] --> B["distributeRewards reads getActiveGauges"]
    B --> C["VULN both gauges are pushed with no token check"]
    C --> D["Each gauge receives 50 RWA"]
    D --> E["Staker of the unregistered gauge claims 50"]
    E --> F["Registered gauge is left with half of the intended rewards"]
```

## Impact

Reward tokens that should have gone entirely to the registered gauge are split with a gauge that never opted into that token. The registered gauge's stakers lose 50 of 100 RWA. The finding also notes that a gauge which cannot accept the token would make the transfer fail. This run shows the mis-allocation, which is the case where the transfer succeeds.

## Remediation

Skip gauges that are not in `gaugeRewardTokens` for this token, and divide the balance by the eligible count. That is `distributeRewardsFixed`. The stranger then claims 0 and the registered gauge holds 100.

## Fix

**Distribute only to gauges registered for the reward token.** `distributeRewards` skips every
active gauge whose `gaugeRewardTokens[gauge][token]` flag is false, before the gauge is pushed into
`activeCycleGauges`, paid or credited. The share is computed over the registered gauges only. That
is the only change: the storage layout, the interface and `distributeRewardsFixed` are as before.

```diff
     function distributeRewards() external {
         address[] memory activeGauges = controller.getActiveGauges();
         uint256 count;
-        uint256 each = token.balanceOf(address(this)) / activeGauges.length;
+        uint256 eligible; // FIX: only gauges registered for the token share the balance
         for (uint256 i = 0; i < activeGauges.length; i++) {
+            if (gaugeRewardTokens[activeGauges[i]][address(token)]) eligible += 1;
+        }
+        uint256 each = token.balanceOf(address(this)) / eligible;
+        for (uint256 i = 0; i < activeGauges.length; i++) {
             address gauge = activeGauges[i];
-            activeCycleGauges[address(token)].push(gauge); // @> VULN: no gaugeRewardTokens[gauge][token] check
+            if (!gaugeRewardTokens[gauge][address(token)]) continue; // FIX: skip gauges not registered for the token
+            activeCycleGauges[address(token)].push(gauge);
             count += 1;
             if (count >= MAX_ACTIVE_GAUGES) break;
             token.transfer(gauge, each);
```

**Why it stops the exploit.** The attack needs the distributor to pay the unregistered gauge the
attacker staked in. With the fix the loop reaches that gauge first, finds its flag false and moves
on: no push, no transfer, no `accountReward`. The registered gauge receives all 100 RWA and the
attacker's `claim` returns 0. The run's check that it diverted 50 RWA (`require(stolen == 50e18)`)
reverts with `half diverted`, so the sink holds 0 RWA. Replaying the same steps without that check
gives a 0 claim, 100 RWA on the registered gauge and only the registered gauge in
`activeCycleGauges`.

**Provenance.** Pashov Audit Group's recommendation for H-29: include a gauge only if
`gaugeRewardTokens[activeGauges[i]][token]` is set. The patch writes it as an early `continue`,
which has the same effect as the recommended `if` with fewer changed lines. No Regnum Aurum fix
commit or fix-review note for this finding was found: the May 2025 report is no longer at the
linked path in pashov/audits, and no public Regnum Aurum source repository was found. In the real
contract the collected gauges are paid in a later step. In this reduction the same loop pays them
and divides by `activeGauges.length`, so the divisor is changed to the registered count as well;
otherwise the unregistered gauge's share would stay stuck in the distributor.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66191-h-29-gaugerewardsdistributor-distributes-rewards-to-gauges-n.sol](patch/src/test/66191-h-29-gaugerewardsdistributor-distributes-rewards-to-gauges-n.sol);
[test/66191-h-29-gaugerewardsdistributor-distributes-rewards-to-gauges-n_patch.sol](test/66191-h-29-gaugerewardsdistributor-distributes-rewards-to-gauges-n_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unregistered_gauge_takes_half` (control, original code) | PASS: attacker claims 50 RWA, registered gauge holds 50 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `half diverted`; replayed steps: claim 0, registered gauge holds 100 RWA, distributor holds 0 |
| `test_patched_registeredGaugesShareTheBalance` (functionality) | PASS: 90 RWA split 45/0/45 across two registered gauges and one unregistered; the staker claims 45; after the third gauge registers, the next 90 RWA splits 30/30/30 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed distributor. "Go to the fix" stops on the check that skips the
unregistered gauge.

## How to reproduce

```bash
cd 66191-h-29-gaugerewardsdistributor-distributes-rewards-to-gauges-n_exp
forge test -vv
```

`test_exploit_unregistered_gauge_takes_half` asserts a 50 RWA claim, 50 left on the registered gauge, and the stranger's flag still false. `test_control_filter_sends_the_full_balance_to_the_registered_gauge` asserts a 0 claim and a 100 RWA balance on the registered gauge.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66191-h-29-gaugerewardsdistributor-distributes-rewards-to-gauges-n.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
- The finding quotes the `getActiveGauges` loop and the `addGaugeRewardToken` guard. The reduction keeps that loop.
