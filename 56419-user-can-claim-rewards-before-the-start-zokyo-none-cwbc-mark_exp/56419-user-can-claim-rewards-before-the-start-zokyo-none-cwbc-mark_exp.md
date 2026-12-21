# CWBC — `Arkouda.claimReward` mints before `rewardGenerationStartTime` is set

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/logic/reward-calculation · vuln/logic/missing-check
>
> **Reproduction:** Local Foundry reproduction. `rewardGenerationStartTime` stays 0. No fork. Trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56419-user-can-claim-rewards-before-the-start-zokyo-none-cwbc-mark.md -->
<!-- date: 2022-02 -->

## Root cause

`rewardGenerationStartTime` defaults to 0 and is written by a separate `startRewardGeneration` call. `claimReward` never rejects 0, so `block.timestamp >= rewardGenerationStartTime` is true before rewards are started. A holder whose NFT was acquired at timestamp 1, observed in the block at timestamp `1 + 10 days`, mints `10 * BASE_REWARD` = 100 ARK.

```solidity
require(block.timestamp >= rewardGenerationStartTime, "before start");
// @> VULN:
lastReward = daysHeld * BASE_REWARD;
```

The block timestamp is set once for the whole transaction. `run()` does not warp.

## Attack path

```mermaid
flowchart TD
    A["NFT acquired at timestamp 1"] --> B["This block is 10 days later"]
    B --> C["rewardGenerationStartTime is still 0"]
    C --> D["timestamp >= 0 passes"]
    D --> E["claim multiplies 10 days by 10 ARK"]
    E --> F["100 ARK is minted before the start"]
```

## PoC

The exploit asserts the start time is still 0, `lastDays` is 10, and the mint is 100 ARK. Those 100 ARK are transferred to the holder.

The fixed claim reverts with `"not started"` and mints 0.

```bash
cd 56419-user-can-claim-rewards-before-the-start-zokyo-none-cwbc-mark_exp
forge test -vv
```

## Remediation

Require `rewardGenerationStartTime != 0` before the timestamp comparison, and set the start once.

## Fix

**Reject claimReward while rewardGenerationStartTime is still 0.** `claimReward` now requires `rewardGenerationStartTime != 0` before the timestamp comparison. Storage layout and the rest of the function are unchanged. `startRewardGeneration` already sets the start once.

```diff
         holdersChecked += 1;
-        // rewardGenerationStartTime == 0 is not rejected.
+        require(rewardGenerationStartTime != 0, "not started");
         require(block.timestamp >= rewardGenerationStartTime, "before start");
```

**Why it stops the exploit.** The holder still mints the NFT and calls `claimReward` while `rewardGenerationStartTime` is 0. The new check reverts with `not started` before `block.timestamp >= rewardGenerationStartTime` can pass, so `lastReward` stays 0 and 0 ARK is minted. After `startRewardGeneration`, a holder who has held for 10 days still claims `10 * BASE_REWARD` = 100 ARK.

**Provenance.** Zokyo's finding ([report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-02-27-CWBC.md)) says `rewardGenerationStartTime` is not checked against 0, so the timestamp condition is always true, and recommends adding the necessary conditions. No protocol fix commit was found. The patch uses the concrete check the PoC's `ArkoudaFixed` control already applies.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56419-user-can-claim-rewards-before-the-start-zokyo-none-cwbc-mark.sol](patch/src/test/56419-user-can-claim-rewards-before-the-start-zokyo-none-cwbc-mark.sol); [test/56419-user-can-claim-rewards-before-the-start-zokyo-none-cwbc-mark_patch.sol](test/56419-user-can-claim-rewards-before-the-start-zokyo-none-cwbc-mark_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_claims_before_start` (control, original code) | PASS: start time still 0, 100 ARK minted and sent to the holder |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `not started`; 0 ARK minted, supply stays 0 |
| `test_patched_claimAfterStartMintsHeldDays` (claim after start) | PASS: after `startRewardGeneration`, 10 days mint 100 ARK and the transfer succeeds |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the `rewardGenerationStartTime != 0` check that now reverts.

## References

- AuditVault finding 56419
- Report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-02-27-CWBC.md
