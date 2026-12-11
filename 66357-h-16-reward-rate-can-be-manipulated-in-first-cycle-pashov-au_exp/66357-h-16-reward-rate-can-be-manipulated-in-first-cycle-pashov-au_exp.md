# Regnum Aurum: a second notify in the first cycle replaces the reward rate (66357)

> **Vulnerability classes:** `vuln/logic/reward-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66357-h-16-reward-rate-can-be-manipulated-in-first-cycle-pashov-au.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Distributor holds 1000e18 plus 1000 wei. The cycle pays only 1000 wei, so the 1000e18 is not distributed |
| **Vulnerable contract** | `GaugeRewardsDistributor._handleRewardNotification` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | first-cycle rate is assigned, not accrued |

## TL;DR

Before `firstCycleStart`, every notify sets `rd.rate = amount / firstCycleDuration` and returns. An honest notify of `1000e18` would pay `1e18` per second for 1000 seconds. A following notify of 1000 wei replaces that rate with 1. `cyclePayout` is then 1000 wei. The `1000e18` stays in the distributor. This page is AuditVault 66357.

## The vulnerable code

```solidity
rd.rate = this.quoteRate(amount, firstCycleDuration);
// quoteRate returns amount / duration and does not add to the previous rate
// @> VULN: replaces the rate; prior rewards in this cycle are not accrued
```

Accrue inside the first cycle:

```diff
- rd.rate = amount / firstCycleDuration;
+ rd.rate += amount / firstCycleDuration;
```

## Root cause

The first-cycle branch never adds the new amount onto rewards already notified. `lastUpdateTime` is also moved to now, so the previous rate is not settled before it is overwritten. The stored rate describes only the latest notify.

## Preconditions

- `block.timestamp` is below `firstCycleStart`.
- `getFirstCycleDuration` is 1000.
- The honest amount is `1000e18` and the second amount is 1000 wei.

## Attack walkthrough

1. The honest notify transfers `1000e18` into the distributor.
2. `quoteRate` returns `1000e18 / 1000`.
3. A second notify transfers 1000 wei and `quoteRate` returns 1.
4. `rd.rate` is 1. The earlier rate is gone.
5. `cyclePayout` is `1 * 1000 = 1000` wei.
6. Balance minus that payout is the original `1000e18`.
7. The control adds the two rates and the stored rate is `1e18 + 1`.

## Diagrams

```mermaid
flowchart TD
    A["Honest notify of 1000e18"] --> B["Rate becomes amount over 1000 seconds"]
    B --> C["Dust notify of 1000 wei"]
    C --> D["VULN rate is replaced with 1"]
    D --> E["Cycle payout is 1000 wei"]
    E --> F["1000e18 stays in the distributor"]
    B --> G["Control adds the new rate"]
    G --> H["Control pays both notifies"]
```

## Impact

Stakers who were owed the `1000e18` notify earn 1000 wei over the whole first cycle. The tokens sit in the distributor and are not claimable at the honest rate. Any later notify before `firstCycleStart` can repeat the wipe. Finding 66357 is this same H-16.

## Fix

**Accrue the first-cycle reward rate instead of replacing it.** In the first-cycle branch of
`_handleRewardNotification`, `rd.rate = quoteRate(...)` becomes `rd.rate += quoteRate(...)`.
The only other change is the comment on `quoteRate`, which no longer carries the VULN marker.
Storage layout and interface are unchanged.

```diff
     function quoteRate(uint256 amount, uint256 duration) public pure returns (uint256) {
-        return amount / duration; // @> VULN: S3 replaces the rate; prior rewards in this cycle are not accrued
+        return amount / duration; // S3 rate for this notify alone; the caller adds it to the stored rate
     }
@@
         if (timestamp < firstCycleStart) {
             uint256 firstCycleDuration = getFirstCycleDuration();
             if (firstCycleDuration > 0) {
-                rd.rate = this.quoteRate(amount, firstCycleDuration);
+                rd.rate += this.quoteRate(amount, firstCycleDuration); // FIX: accrue, do not replace, the first-cycle rate
                 rd.lastUpdateTime = timestamp;
                 rd.periodFinish = firstCycleStart;
                 return;
```

**Why it stops the exploit.** The attack needs the 1000-wei notify to overwrite the rate of the
1000e18 notify. With the fix it adds 1 to the stored `1e18`, so the rate is `1e18 + 1` and
`cyclePayout` is `1000e18 + 1000` wei, the whole balance of the distributor. The run's check
that the cycle pays only the dust fails, `run()` reverts with `cycle pays more than the dust notify`,
and nothing is left stuck.

**Provenance.** Pashov's recommendation for H-16: "Accrue the rewards in the first cycle." The
report gives no code and no fix commit. The 2025-05-06 report is no longer in `pashov/audits`,
the later Regnum Aurum reviews there do not cover `GaugeRewardsDistributor`, and the Regnum Aurum
contracts repository is not public, so the fix the protocol shipped could not be checked. Every
first-cycle notify ends at the same `periodFinish` (`firstCycleStart`), so adding
`amount / firstCycleDuration` to the stored rate pays each notify in full by then. That is the
same rate as recomputing `(leftover + amount) / remaining`. The PoC's control contract
`GaugeRewardsDistributorFixed` uses the same `+=`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66357-h-16-reward-rate-can-be-manipulated-in-first-cycle-pashov-au.sol](patch/src/test/66357-h-16-reward-rate-can-be-manipulated-in-first-cycle-pashov-au.sol);
[test/66357-h-16-reward-rate-can-be-manipulated-in-first-cycle-pashov-au_patch.sol](test/66357-h-16-reward-rate-can-be-manipulated-in-first-cycle-pashov-au_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_dust_notify_zeros_the_cycle` (control, original code) | PASS: cycle payout 1000 wei, 1000e18 stuck in the distributor |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `cycle pays more than the dust notify`; replaying both notifies gives rate `1e18 + 1` and cycle payout `1000e18 + 1000`, 0 stuck |
| `test_patched_firstCycleNotifiesAccrue` (functionality) | PASS: one 100e18 notify sets rate `1e17` and pays 100e18; notifies of 100e18, 200e18 and 300e18 give rate `6e17` and pay 600e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed distributor. "Go to the fix" stops on the second notify, where the
dust rate is now added to the stored rate.

## How to reproduce

```bash
cd 66357-h-16-reward-rate-can-be-manipulated-in-first-cycle-pashov-au_exp
forge test -vv
```

`output.txt` is the captured passing run. The control test checks the recommended fix.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66357-h-16-reward-rate-can-be-manipulated-in-first-cycle-pashov-au.md
- Report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
- Provenance: Pashov Regnum Aurum review 2025-05-06, GaugeRewardsDistributor._handleRewardNotification. The first-cycle branch is quoted in the finding.
