# KittenSwap: gauge deactivation destroys accrued rewards

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-05-07.md -->

## Root cause

Voter.killGauge sets claimable[_gauge]=0, permanently destroying a gauge's already-accrued rewards; because _updateFor already advanced supplyIndex[_gauge] to the global index, reviveGauge cannot re-accrue them. Two equally-weighted gauges each accrue 100e18; killing then reviving gauge A makes it receive 0 on distribution while identical gauge B receives its full 100e18, and the equivalent base tokens are stranded in the Voter forever.

```solidity
        require(msg.sender == emergencyCouncil, "not emergency council");
        require(isAlive[_gauge], "gauge already dead");
        isAlive[_gauge] = false;
        claimable[_gauge] = 0; // @> VULN (this line)
```

## Why it's exploitable here

Voter.killGauge sets claimable[_gauge]=0, permanently destroying a gauge's already-accrued rewards; because _updateFor already advanced supplyIndex[_gauge] to the global index, reviveGauge cannot re-accrue them. Two equally-weighted gauges each accrue 100e18; killing then reviving gauge A makes it receive 0 on distribution while identical gauge B receives its full 100e18, and the equivalent base tokens are stranded in the Voter forever.

## Attack path

```mermaid
flowchart TD
  S0["Setup: gauge alive flag"]
  S1["Reward accrual routine"]
  S2["Gauge reward index read"]
  S3["Distribute pays accrued rewards"]
  S4["killGauge zeroes accrued rewards"]
  H["Voter.killGauge sets claimable'_gauge'=0, permanently destro"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L93** — Setup: gauge alive flag: Setup: the Voter tracks whether each gauge is active in isAlive, which gates reward distribution.
2. **L143** — Reward accrual routine: _updateFor advances a gauge's accrued rewards up to the global index whenever emissions are notified.
3. **L147** — Gauge reward index read: The gauge's stored supplyIndex is loaded; its delta to the global index becomes newly claimable rewards.
4. **L165** — Distribute pays accrued rewards: distribute settles a gauge's claimable rewards, but killGauge can intervene before it runs.
5. **L180** — killGauge zeroes accrued rewards: Root cause: killGauge sets claimable[_gauge] = 0, discarding rewards the gauge had already accrued.
6. **L185** — reviveGauge cannot restore them: reviveGauge re-enables the gauge, but supplyIndex is already at the global index, so the zeroed rewards can never re-accrue.
7. **L200** — Revived gauge distributes zero: Distribution moves base tokens with a real transfer, yet the revived gauge now pays 0 while its stranded rewards stay in the Voter.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58153-h-02-loss-of-claimable-rewards-upon-gauge-deactivation-pasho_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Keep a killed gauge's accrued rewards and pay them once it is revived.** `killGauge` no longer
sets `claimable[_gauge] = 0`, and `distribute` pays a gauge only while `isAlive[_gauge]` is true.
Killing still stops payouts to the gauge, but the rewards it accrued before the kill stay booked
to it and are paid after `reviveGauge`. The storage layout and the external interface are
unchanged.

```diff
     function distribute(address _gauge) public {
         _updateFor(_gauge); // should set claimable to 0 if killed
         uint _claimable = claimable[_gauge];
-        if (_claimable > 0) {
+        if (_claimable > 0 && isAlive[_gauge]) { // FIX: a killed gauge keeps its claimable but is not paid until revived
             claimable[_gauge] = 0;
             _safeTransfer(base, _gauge, _claimable);
             emit DistributeReward(msg.sender, _gauge, _claimable);
@@
         require(msg.sender == emergencyCouncil, "not emergency council");
         require(isAlive[_gauge], "gauge already dead");
         isAlive[_gauge] = false;
-        claimable[_gauge] = 0; // @> VULN: accrued rewards permanently zeroed; unrecoverable even after reviveGauge (supplyIndex already advanced, so no re-accrual)
+        // FIX: claimable[_gauge] is no longer zeroed; the accrued rewards are paid out once reviveGauge re-enables the gauge
         emit GaugeKilled(_gauge);
     }
```

**Why it stops the exploit.** The loss comes from `killGauge` wiping the 100e18 gauge A had
accrued, after `_updateFor` had already moved its `supplyIndex` to the global index, so revival
could not re-accrue it. With the fix the 100e18 survives the kill. After `reviveGauge`,
`distribute(gaugeA)` pays gauge A its 100 KITTEN, gauge B gets its 100 KITTEN as before, and the
Voter is left with 0. The run's check that gauge A received nothing reverts with
`gauge A unexpectedly received rewards`, so no loss is marked at the sink.

**Provenance.** Pashov Audit Group's recommendation for H-02
([report](https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-05-07.md)):
let a revived gauge recover its `claimable` rewards. The report lists a fixes-review commit
(`bb528db` in Kittenswap/contracts), but that repository is not public, so the change KittenSwap
shipped could not be checked. The patch implements the recommendation and adds the `isAlive`
check in `distribute` so that a killed gauge is still not paid while it is dead. It does not
cover the finding's second point (emissions notified while a gauge is dead are skipped by
`_updateFor` but still counted in `totalWeight`); this PoC does not exercise that path.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58153-h-02-loss-of-claimable-rewards-upon-gauge-deactivation-pasho.sol](patch/src/test/58153-h-02-loss-of-claimable-rewards-upon-gauge-deactivation-pasho.sol);
[test/58153-h-02-loss-of-claimable-rewards-upon-gauge-deactivation-pasho_patch.sol](test/58153-h-02-loss-of-claimable-rewards-upon-gauge-deactivation-pasho_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_killGauge_destroysClaimableRewards` (control, original code) | PASS: gauge A accrued 100e18, received 0 after kill + revive; gauge B received 100e18; 100e18 stranded in the Voter |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `gauge A unexpectedly received rewards`; replayed step by step, gauge A keeps 100e18 through the kill and receives 100e18 after revival, gauge B 100e18, 0 left in the Voter |
| `test_patched_killedGaugeNotPaidUntilRevived` (functionality) | PASS: a dead gauge is not paid and keeps its 100e18 booked, an alive gauge is paid normally, the kill/revive guards still revert, and after revival the kept 100e18 is paid out |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed Voter. "Go to the fix" stops where the revived gauge A is paid the
rewards it kept.
