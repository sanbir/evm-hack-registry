# BENQI Ignite: a failed QI registration still draws ValidatorRewarder funds

> **Vulnerability classes:** `vuln/logic/reward-calculation` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44251-zeeve-admin-could-drain-validatorrewarder-by-abusing-off-cha.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 200 QI taken from ValidatorRewarder for a registration that failed |
| **Vulnerable contract** | `Ignite.redeemAfterExpiry` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Local synthetic · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | releaseLockedTokens leaves qiRewardEligibility set |

## TL;DR

`registerWithPrevalidatedQiStake` marks the node QI-reward eligible. `releaseLockedTokens(failed=true)` stores the failure and does not clear that flag. `redeemAfterExpiry` still calls `ValidatorRewarder.claimRewards`. The reduced rewarder pays 20% of the 1000 QI stake, so the staker receives 1200 QI and the rewarder loses 200.

## The vulnerable code

```solidity
function releaseLockedTokens(bytes32 nodeId, bool failed) external {
    require(failed, "failed");
    regs[nodeId].failed = true;
}

function redeemAfterExpiry(bytes32 nodeId) external {
    uint256 qiRedemptionAmount = regs[nodeId].qiAmount;
    if (qiRewardEligibilityByNodeId[nodeId]) {
        qiRedemptionAmount += rewarder.claimRewards(regs[nodeId].duration, regs[nodeId].qiAmount);
    }
    token.transfer(msg.sender, qiRedemptionAmount);
}
```

The failed branch should set `qiRewardEligibilityByNodeId[nodeId] = false`.

## Root cause

Failure and reward eligibility are separate flags, and only the failure flag is written.

## Preconditions

- A prevalidated QI stake of 1000 for the report's node id, with a 28 day duration.
- The Zeeve admin path releases that registration as failed. The rewarder is funded.

## Attack walkthrough

1. The staker registers 1000 QI. The node is marked reward-eligible.
2. `releaseLockedTokens` records failure and leaves eligibility true.
3. `redeemAfterExpiry` calls `claimRewards` because the flag is still set.
4. The staker holds 1200 QI. The rewarder holds 800 QI.

## Diagrams

```mermaid
flowchart TD
    A["Register 1000 QI as reward-eligible"] --> B["Release the registration as failed"]
    B --> C["Eligibility flag stays true"]
    C --> D["redeemAfterExpiry calls claimRewards"]
    D --> E["Staker receives 1200 QI and the rewarder loses 200"]
```

## Impact

QI rewards are paid for a registration the off-chain BLS check rejected. This run drains 200 QI from ValidatorRewarder on top of the returned stake.

## Fix

**Clear QI reward eligibility when a registration is released as failed.** `releaseLockedTokens` now writes `qiRewardEligibilityByNodeId[nodeId] = false` after recording the failure. Storage layout and the external interface are unchanged. This is the fix BENQI shipped ([Cyfrin BENQI Ignite report](https://docs.benqi.fi/files/2024-12-11-cyfrin-benqi-ignite-v2.0.pdf), commit `0255923`): the same assignment appears on the failed non-feePaid branch of the public contest tree ([Ignite.sol](https://github.com/Cyfrin/2025-01-benqi/blob/main/ignite/src/Ignite.sol)).

```diff
     function releaseLockedTokens(bytes32 nodeId, bool failed) external {
         require(failed, "failed");
         regs[nodeId].failed = true;
-        // FIX: qiRewardEligibilityByNodeId[nodeId] = false;
+        qiRewardEligibilityByNodeId[nodeId] = false; // FIX: failed QI registrations are no longer reward-eligible
     }
```

**Why it stops the exploit.** The same `run()` still registers 1000 QI and releases the node as failed. The new write clears eligibility, so `run()`'s check that the node is still reward-eligible reverts with `eligibility cleared`. The whole call rolls back: the staker still holds 1000 QI, Ignite holds 0, and ValidatorRewarder keeps 1000 QI. A failed registration that is redeemed after the fix returns only the 1000 QI stake. An eligible registration that is not released as failed still pays the 200 QI reward.

**Provenance.** Cyfrin recommended resetting `qiRewardEligibilityByNodeId` in `releaseLockedTokens`. The report records that BENQI fixed this in commit `0255923` and that Cyfrin verified QI rewards are no longer granted to failed registrations. The `ignite-contracts` repository is private; the public CodeHawks tree shows the shipped assignment. This patch applies that write to the PoC's reduced `releaseLockedTokens`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/44251-zeeve-admin-could-drain-validatorrewarder-by-abusing-off-cha.sol](patch/src/test/44251-zeeve-admin-could-drain-validatorrewarder-by-abusing-off-cha.sol); [test/44251-zeeve-admin-could-drain-validatorrewarder-by-abusing-off-cha_patch.sol](test/44251-zeeve-admin-could-drain-validatorrewarder-by-abusing-off-cha_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_failed_registration_pays_reward` (control, original code) | PASS: staker holds 1200 QI, rewarder holds 800 QI |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `eligibility cleared`; staker 1000 QI, rewarder 1000 QI, Ignite 0 |
| `test_patched_failedRegistrationReturnsOnlyStake` (failed redeem) | PASS: eligibility false, staker receives 1000 QI, rewarder keeps 1000 QI |
| `test_patched_eligibleRegistrationStillPaysRewards` (honest reward path) | PASS: eligible redeem pays 1200 QI to the staker and leaves 800 QI in the rewarder |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed Ignite. "Go to the fix" stops on the eligibility write in `releaseLockedTokens`.

## How to reproduce

```bash
cd 44251-zeeve-admin-could-drain-validatorrewarder-by-abusing-off-cha_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44251-zeeve-admin-could-drain-validatorrewarder-by-abusing-off-cha.md
- Blamed function: https://github.com/Benqi-fi/ignite-contracts/blob/bbca0ddb399225f378c1d774fb70a7486e655eea/src/Ignite.sol#L580-L583
