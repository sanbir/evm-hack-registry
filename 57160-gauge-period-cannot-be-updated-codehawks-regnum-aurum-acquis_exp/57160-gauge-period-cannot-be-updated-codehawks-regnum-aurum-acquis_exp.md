# RAAC gauge: distribute() never calls updatePeriod, so 1000 RAAC stays unclaimable

> **Vulnerability classes:** vuln/logic/state-update · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57160-gauge-period-cannot-be-updated-codehawks-regnum-aurum-acquis.md -->
<!-- date: 2025-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 RAAC stuck in the gauge. The staker's claim returns 0 |
| **Vulnerable contract** | `GaugeController.distribute` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (the controller caller) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `notifyRewardAmount` runs without `updatePeriod`, so an expired period still fills the emission cap |

## TL;DR

`BaseGauge.updatePeriod` is `onlyController`, and `GaugeController` never calls it. `notifyRewardAmount` still rejects `distributed + amount` above the emission cap. The stored period has already ended (`periodFinish` is 1 and `distributed` equals the 1000 cap). The next 1000 RAAC is sent to the gauge, `distribute` reverts with `RewardCapExceeded`, and the staker's claim pays 0. Calling `updatePeriod` first clears `distributed` because `block.timestamp` is past `periodFinish`, and the same 1000 is then paid to the staker.

## Background

Codehawks' February 2025 RAAC contest, reported by 0xb0k0. `BaseGauge.updatePeriod` rolls the period and the emission cap. The report's test funds the gauge, notifies one emission, warps past the period, and shows the next `notifyRewardAmount` reverting with `RewardCapExceeded`. This run starts from that expired state so the failure is visible in one transaction, without `vm.warp`.

## The vulnerable code

```solidity
function distribute(uint256 amount) external {
    // @> VULN: GaugeController never calls updatePeriod, so an expired period still consumes the emission cap
    gauge.notifyRewardAmount(amount);
}
```

The cap check that reverts:

```solidity
if (distributed + amount > emissionCap) revert RewardCapExceeded();
```

## Root cause

The period roll is a separate `onlyController` function, and the only controller entry point that notifies rewards does not call it. After one period of emissions, `distributed` stays at the cap forever. Further notifies revert. Tokens already transferred to the gauge are not accounted, so `claim` pays nothing.

## Preconditions

- `emissionCap` and `distributed` are 1000 RAAC. `periodFinish` is 1, which is before the block timestamp.
- A staker has a non-zero stake.
- The next 1000 RAAC is transferred to the gauge, then `distribute(1000)` is called.

## Attack walkthrough

1. 1000 RAAC is minted and transferred to the gauge.
2. `distribute(1000)` calls `notifyRewardAmount` and does not call `updatePeriod`.
3. `distributed + 1000` is 2000, above the cap. The notify reverts.
4. `claim` computes `accounted - paid`. `accounted` is still 0, so the staker receives 0.
5. The gauge balance is 1000. The control calls `updatePeriod`, which sees the expired period and sets `distributed` to 0, then notifies and the staker receives 1000.

## Diagrams

```mermaid
flowchart TD
    A["Period already ended and distributed equals the 1000 cap"] --> B["1000 RAAC is transferred to the gauge"]
    B --> C["VULN distribute calls notifyRewardAmount and skips updatePeriod"]
    C --> D["Cap check reverts RewardCapExceeded"]
    D --> E["Staker claim pays 0"]
    E --> F["1000 RAAC stays in the gauge"]
    C --> G["Control calls updatePeriod first and clears distributed"]
    G --> H["Notify accounts the 1000 and the staker receives it"]
```

## Impact

The staker is owed a period of rewards and receives 0. The 1000 RAAC sits in the gauge with `accounted == 0`, so no claim can move it. Every later notify of a full emission reverts the same way. The control empties the gauge into the staker.

## Remediation

Call `gauge.updatePeriod()` from the controller before `notifyRewardAmount`. `updatePeriod` already resets `distributed` when `block.timestamp >= periodFinish`.

## Fix

**Roll the gauge period in distribute before notifying the reward.** `GaugeController.distribute`
now calls `gauge.updatePeriod()` before `gauge.notifyRewardAmount()`. Nothing else changes:
`BaseGauge` keeps its `onlyController` period roll and its emission cap check, and the storage
layout and interface are the same.

```diff
     function distribute(uint256 amount) external {
-        // @> VULN: GaugeController never calls updatePeriod, so an expired period still consumes the emission cap
+        gauge.updatePeriod(); // FIX: roll an ended period first, so its emission cap no longer applies
         gauge.notifyRewardAmount(amount);
     }
```

**Why it stops the exploit.** The 1000 RAAC got stuck because the notify was checked against the
ended period's full cap. Now `updatePeriod` runs first: `block.timestamp` is past `periodFinish`
(1), so it starts a new 7-day period and sets `distributed` to 0. The 1000 RAAC notify fits under
the 1000 cap, `accounted` becomes 1000, and the staker's claim pays all 1000. The run's own check
that the notify reverted then fails with `notify`, and nothing is left in the gauge. Within a
running period `updatePeriod` does nothing, so the cap still limits each period to 1000.

**Provenance.** The Codehawks report recommends calling the gauge's `updatePeriod()` from the gauge
controller. No RAAC fix commit or sponsor fix log was found for this finding, so the patch follows
the recommendation. It adds the call to the controller's only notify path. The PoC's
`distributeFixed` already did this for the control, and it is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57160-gauge-period-cannot-be-updated-codehawks-regnum-aurum-acquis.sol](patch/src/test/57160-gauge-period-cannot-be-updated-codehawks-regnum-aurum-acquis.sol);
[test/57160-gauge-period-cannot-be-updated-codehawks-regnum-aurum-acquis_patch.sol](test/57160-gauge-period-cannot-be-updated-codehawks-regnum-aurum-acquis_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_expired_period_sticks_1000_rewards` (control, original code) | PASS: notify reverts, claim 0, 1000 RAAC stays in the gauge |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `notify`; replaying the same steps on the same contracts pays the staker 1000 RAAC and empties the gauge |
| `test_patched_capStillEnforcedWithinPeriod` (functionality) | PASS: a second emission in the same period reverts with `RewardCapExceeded`; after the period ends the next 1000 is accepted and the staker claims 2000 over two periods |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed controller. "Go to the fix" stops on the `updatePeriod()` call that now
runs before the notify.

## How to reproduce

```bash
cd 57160-gauge-period-cannot-be-updated-codehawks-regnum-aurum-acquis_exp
forge test -vv
```

`test_exploit_expired_period_sticks_1000_rewards` asserts the notify reverts, the claim is 0, and the gauge holds 1000. `test_control_update_period_pays_staker_1000` asserts the staker receives 1000 and the gauge is empty. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/57160-gauge-period-cannot-be-updated-codehawks-regnum-aurum-acquis.md
- `BaseGauge.updatePeriod`: https://github.com/Cyfrin/2025-02-raac/blob/89ccb062e2b175374d40d824263a4c0b601bcb7f/contracts/core/governance/gauges/BaseGauge.sol#L452
