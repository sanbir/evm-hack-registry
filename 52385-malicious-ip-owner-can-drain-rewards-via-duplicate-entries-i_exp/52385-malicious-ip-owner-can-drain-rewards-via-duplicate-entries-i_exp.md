# Duplicate ip entries take the whole even-split reward

> **Vulnerability classes:** vuln/logic/duplicate-claim · vuln/defi/reward-drain

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/52385-malicious-ip-owner-can-drain-rewards-via-duplicate-entries-i.md -->
<!-- date: 1970-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | One ip listed three times is paid 15. Each of the 3 members was owed 5 |
| **Vulnerable contract** | `EvenSplitGroupPool.distributeRewards` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 1970-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Reward shares are computed for every array entry before that ip's debt is increased |

```mermaid
flowchart TD
    A["A pool of 15 is shared by 3 members, 5 each"] --> B["claimReward is called with the same ip three times"]
    B --> C["Each copy is allotted 5 while debt is still 0"]
    C --> D["VULN the three transfers pay 15 to that one ip"]
    C --> E["Control adds the debt before the next copy is scored"]
    E --> F["That ip is paid 5 and the other 10 stays in the pool"]
```

## TL;DR

`claimReward` forwards the caller's `ipIds` into `distributeRewards`. `_getAvailableReward` sets every entry to `poolBalance / totalIps` and subtracts the debt recorded so far. The debt is increased only after that whole array has been built.

A pool of 15 with 3 members owes 5 to each. Passing the same ip three times allots 5 + 5 + 5. The pool pays 15 to that ip and is left empty. The control increases debt inside the loop, pays 5 once, and leaves 10.

The finding has no month, so the date marker is 1970-01.

## The vulnerable code

```solidity
uint256 per = poolBalance / totalIps;
rewardPerIpStored = per;
rewards[i] = per - rewardDebt[ipIds[i]];
rewardDebt[ipIds[i]] += rewards[i];
token.transfer(ipIds[i], rewards[i]); // @> VULN: a repeated ip was allotted a full share before debt moved
```

## Impact

The other two members' 10 is paid to the duplicated ip. A unique list pays each member 5.

## Fix

**Score each ip against the debt already recorded in the payout loop.** `distributeRewards` no longer precomputes every share through `_available`. It computes `rewardsPerIp` once, then for each entry sets `rewards[i] = rewardsPerIp - rewardDebt[ipIds[i]]` and writes that debt before the next entry is scored. Storage layout and the external interface are unchanged. This is the fix Story shipped ([protocol-core-v1 commit 110175ae](https://github.com/storyprotocol/protocol-core-v1/commit/110175ae7e7f078023d9644bcd96f1f8b1498794)).

```diff
-    // Quoted distributeRewards. The debt write is after every share is known.
+    // Quoted distributeRewards. Each copy is scored against the debt already recorded.
     function distributeRewards(address[] calldata ipIds) external returns (uint256[] memory rewards) {
-        rewards = _available(ipIds);
-        uint256 sum = 0;
-        for (uint256 i = 0; i < ipIds.length; i++) {
-            sum += rewards[i];
-        }
+        rewards = new uint256[](ipIds.length);
+        uint256 rewardsPerIp = poolBalance / totalIps;
+        rewardPerIpStored = rewardsPerIp;
+        uint256 sum = rewardsPerIp * ipIds.length;
         totalRewards = sum;
         if (sum == 0) return rewards;
         for (uint256 i = 0; i < ipIds.length; i++) {
+            rewards[i] = rewardsPerIp - rewardDebt[ipIds[i]]; // FIX: a later copy sees the debt just written
             if (rewards[i] == 0) continue;
             rewardDebt[ipIds[i]] += rewards[i];
-            token.transfer(ipIds[i], rewards[i]); // @> VULN: a repeated ip was allotted a full share before debt moved
+            token.transfer(ipIds[i], rewards[i]);
```

**Why it stops the exploit.** The attack lists the same ip three times. On the original pool every copy is allotted 5 while debt is still 0, so that ip is paid 15 and the pool is emptied. With the fix the first copy is allotted 5, debt is raised to 5, and the ip is paid 5. The second and third copies then compute `5 - 5 = 0` and are skipped. The run's check that Alice holds 15 (`require(..., "one ip took 15")`) reverts. Replaying the same three-copy claim on a fresh patched pool pays Alice 5, leaves 10 in the pool, and records one transfer.

**Provenance.** Halborn recommended rejecting duplicate `ipIds`. Story instead shipped commit `110175ae` (PR #297): `distributeRewards` scores each ip inside the payout loop and updates `ipRewardDebt` immediately, so a later copy of the same ip gets 0. The patch applies that payout-loop change to this model. The commit's `_getRewardPerIp` helper and the view-only `_getAvailableReward` refactor are left out; the model's `_available` helper is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/52385-malicious-ip-owner-can-drain-rewards-via-duplicate-entries-i.sol](patch/src/test/52385-malicious-ip-owner-can-drain-rewards-via-duplicate-entries-i.sol); [test/52385-malicious-ip-owner-can-drain-rewards-via-duplicate-entries-i_patch.sol](test/52385-malicious-ip-owner-can-drain-rewards-via-duplicate-entries-i_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_duplicate_ip_takes_15` (control, original code) | PASS: the duplicated ip receives 15, the pool is empty |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `one ip took 15`; replaying the claim pays Alice 5, the pool keeps 10, one transfer |
| `test_patched_uniqueListPaysEachMember` (functionality) | PASS: three distinct ips each receive 5 and the pool is emptied; a second claim of those ips pays 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed pool. "Go to the fix" stops on the second copy, which is now scored against the debt just written and gets 0.

## How to reproduce

```bash
cd 52385-malicious-ip-owner-can-drain-rewards-via-duplicate-entries-i_exp
forge test -vv
```

`test_exploit_duplicate_ip_takes_15` asserts the duplicated ip receives 15 and the pool is empty. `test_control_duplicate_ip_is_paid_once` asserts that ip receives 5 and 10 stays in the pool.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/52385-malicious-ip-owner-can-drain-rewards-via-duplicate-entries-i.md
- Halborn report: Story Proof of Creativity Protocol
