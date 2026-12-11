# dForce — one redeem fills the global daily limit and delays the next user 86400 seconds

> **Vulnerability classes:** vuln/logic/state-update · vuln/dos/lockup

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/34259-manipulation-of-global-daily-limits-on-timelockstrategy-mixb.md -->
<!-- date: 2023-09 -->

## Key info

| | |
|---|---|
| **Protocol** | dForce TimeLockStrategy |
| **Finding** | MixBytes dForce Lending v2, AuditVault 34259 |
| **Vulnerable code** | `TimeLockStrategy.calculateTimeLockParams` |
| **Harm** | A victim redeeming 10 tokens waits 86400 seconds. Without the filled bucket the same redeem is instant |
| **Chain** | local synthetic |

## TL;DR

`currentDailyAmount` is stored once per asset. Every outgoing transfer adds to it. The attacker redeems 1000 tokens, which is the mid daily limit, and their own delay is 3600 seconds. The victim then redeems 10 tokens, under the 100 token single minimum. The bucket is 1010, above the mid daily limit, so the victim's delay is `maxDailyWaitSeconds`, 86400. `claim` reverts in this block. The market holds 1010 tokens. The control redeems the victim while the bucket is empty: the delay is 0 and the 10 tokens return immediately.

The audited repository is no longer public. The reduction follows the verified `TimeLockStrategy` ABI: `assetData(currentDailyAmount, dailyStartTime)`, the four limit fields, and `calculateTimeLockParams` as the function that both returns the delay and writes the daily total.

## The vulnerable code

```solidity
uint256 next = data.currentDailyAmount + amount;
// @> VULN: currentDailyAmount is global, so this caller raises the delay tier for everyone else
data.currentDailyAmount = next;
delay = _delay(asset, amount, next);
```

`_delay` returns 0 only when both the single amount and the daily total are within the minimums. It returns 86400 when the daily total is above the mid limit.

## Root cause

The daily statistic is not keyed by the account that transferred. One large outgoing transfer moves every later transfer, including a tiny one, into a longer timelock. The owner can reset the asset data. Until then the bucket stays high.

## Preconditions

Limits are 100 minimum and 1000 mid, for both a single transfer and the daily total. Waits are 0, 3600, and 86400 seconds. The attacker can redeem 1000 tokens. The victim redeems 10.

## Attack walkthrough

1. Attacker redeem of 1000. Daily total becomes 1000. Delay is 3600. The 1000 tokens are escrowed.
2. Victim redeem of 10. Daily total becomes 1010. Delay is 86400. The 10 tokens are escrowed.
3. `claim` for the victim reverts. The market holds 1010 tokens.

The control is the victim redeem with an empty bucket. Delay is 0. The victim's balance is unchanged and `pending` is 0.

## Diagrams

```mermaid
flowchart TD
    A["Daily limits are 100 and 1000"] --> B["Attacker redeems 1000"]
    B --> C["Global daily total becomes 1000"]
    C --> D["Victim redeems 10"]
    D --> E["Daily total becomes 1010"]
    E --> F["Victim delay is 86400 seconds"]
    F --> G["Market holds 1010 tokens and claim reverts"]
```

## Impact

The victim's 10 tokens, which the single-transfer minimum would have released immediately, are locked for 86400 seconds. The market holds those 10 plus the attacker's 1000 until each delay elapses or the owner resets the asset. Any later user in the same day is pushed up the same ladder.

## Remediation

Track the daily total per account, or stop letting one account's transfer select the delay tier for a different account. The client's note says they planned a different delay strategy. This build shows the global bucket as audited.

## Fix

**Keep the daily outgoing total per account instead of one bucket per asset.**
`calculateTimeLockParams` now loads the daily data from a new `accountData[asset][account]`
mapping, keyed by the account it is already passed. The delay ladder, the limits and the waits
are unchanged. The new mapping is appended after the last state variable. The asset-wide
`assetData` stays in place (the exploit still reads it) but is no longer written.

```diff
     mapping(address => AssetData) public assetData;
-
+    mapping(address => mapping(address => AssetData)) public accountData; // FIX: asset => account => daily data
     constructor() {
```

```diff
-    function calculateTimeLockParams(address asset, uint256 amount, address) external returns (uint256 delay) {
+    function calculateTimeLockParams(address asset, uint256 amount, address account) external returns (uint256 delay) {
         require(msg.sender == controller, "controller");
-        // @> VULN: currentDailyAmount is global, so this caller raises the delay tier for everyone else
-        AssetData storage data = assetData[asset];
+        // FIX: the daily total is kept per account, so one caller's amount no longer sets another caller's tier
+        AssetData storage data = accountData[asset][account];
         uint256 next = data.currentDailyAmount + amount;
         data.currentDailyAmount = next;
         delay = _delay(asset, amount, next);
```

**Why it stops the exploit.** The attack relies on the attacker's 1000-token redeem raising the
daily total that the victim's redeem is classified against. With the fix, the 1000 goes into the
attacker's own bucket and gets the attacker's own 3600-second delay. The victim's bucket starts
empty, so the 10-token redeem sees a daily total of 10. That is within both 100-token minimums, so
the delay is 0 and the 10 tokens come back in the same call. `run()` checks that the victim was
pushed to 86400 seconds and reverts with `victim delay`. The whole run is rolled back and the
market holds 0 tokens. Each account is still rate-limited on its own total: an account that
redeems 1000 and then 10 gets 3600 and then 86400 seconds.

**Provenance.** MixBytes recommends reworking the global daily limits so they cannot be
manipulated, without giving code. dForce acknowledged the finding ("working on a more
sophisticated strategy") and shipped no fix for it. The verified Base implementation
`0xeae18e7d342d03a5fb0492060557f979b9e9a92f` and the current
[UnitusLabs/Contracts `src/TimeLockStrategy.sol`](https://github.com/UnitusLabs/Contracts/blob/main/src/TimeLockStrategy.sol)
still add every caller's amount to `assetData[_asset].currentDailyAmount`. Keying the total by
account is our implementation of the recommendation, and the first option in the Remediation above.
It uses the `_caller` argument that `calculateTimeLockParams` already receives. The trade-off: a
per-account limit no longer caps the asset's total outflow per day, so a holder who splits funds
across many accounts gets the lower tiers on each. The single-transfer tiers still apply to every
redeem.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/34259-manipulation-of-global-daily-limits-on-timelockstrategy-mixb.sol](patch/src/test/34259-manipulation-of-global-daily-limits-on-timelockstrategy-mixb.sol);
[test/34259-manipulation-of-global-daily-limits-on-timelockstrategy-mixb_patch.sol](test/34259-manipulation-of-global-daily-limits-on-timelockstrategy-mixb_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attack` (control, original code) | PASS: attacker delay 3600, victim delay 86400, victim's 10 pending, claim reverts, market holds 1010 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `victim delay`; market holds 0, victim keeps 10. The same two redeems made directly give delays 3600 and 0, buckets 1000 and 10 |
| `test_patched_dailyLimitStillAppliesPerAccount` (functionality) | PASS: one account's 1000 then 10 get 3600 then 86400; another account's 50 + 50 stay instant; the 1010 is claimable after 86400 seconds |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed strategy. "Go to the fix" stops on the victim's redeem, which now
reads the victim's own daily total.

## How to reproduce

```bash
cd 34259-manipulation-of-global-daily-limits-on-timelockstrategy-mixb_exp
forge test -vv
```

## Sources

- AuditVault finding 34259
- https://github.com/mixbytes/audits_public/blob/master/dForce/Lending%20v2/README.md
- `TimeLockStrategy.sol` in dforce-network/LendingContracts at `6f3a7b6946d8226b38e7f0d67a50e68a28fe5165`, and the verified Base implementation `0xeae18e7d342d03a5fb0492060557f979b9e9a92f`
