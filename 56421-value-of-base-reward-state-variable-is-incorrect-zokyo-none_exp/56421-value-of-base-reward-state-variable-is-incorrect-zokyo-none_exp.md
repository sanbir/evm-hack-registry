# CWBC — `Arkouda.BASE_REWARD` is 10 ARK instead of 3 ARK per day

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/missing-validation
>
> **Reproduction:** Local Foundry reproduction of the constant. Ten days mints 100 ARK instead of 30. No fork. Trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56421-value-of-base-reward-state-variable-is-incorrect-zokyo-none.md -->
<!-- date: 2022-02 -->

## Root cause

`BASE_REWARD` is 10 ARK. The stated minimum tier is 3 ARK per day. `claimReward` pays `daysHeld * BASE_REWARD`. Rewards have already started, so this is not the pre-start claim.

An NFT acquired at timestamp 1, claimed in the block at `1 + 10 days`, mints 100 ARK. The spec amount is 30 ARK. The extra 70 ARK is transferred to the holder.

```solidity
specReward = daysHeld * SPEC_PER_DAY;
// @> VULN:
lastReward = daysHeld * BASE_REWARD;
```

`run()` does not warp. The block timestamp is fixed for the transaction.

## Attack path

```mermaid
flowchart TD
    A["Holder has 10 days on the NFT"] --> B["Spec reward is 30 ARK"]
    B --> C["claim multiplies days by BASE_REWARD 10"]
    C --> D["100 ARK is minted"]
    D --> E["70 ARK above the spec is paid to the holder"]
```

## PoC

`BASE_REWARD` is 10 ether, `minted` is 100 ether, `spec` is 30 ether, `excess` is 70 ether. The holder receives the 70 ARK excess.

The fixed contract sets `BASE_REWARD` to 3 ether and the same 10 days mint 30 ARK.

```bash
cd 56421-value-of-base-reward-state-variable-is-incorrect-zokyo-none_exp
forge test -vv
```

## Remediation

Set `BASE_REWARD` to 3 ARK per day, matching the minimum tier.

## Fix

**Set BASE_REWARD to 3 ARK per day.** `Arkouda.BASE_REWARD` changes from `10 ether` to `3 ether`. `claimReward` still pays `daysHeld * BASE_REWARD`. Storage layout and the rest of the interface are unchanged. The existing `ArkoudaFixed` control contract is left as it was.

```diff
 contract Arkouda {
-    uint256 public constant BASE_REWARD = 10 ether;
+    uint256 public constant BASE_REWARD = 3 ether;
     uint256 public constant SPEC_PER_DAY = 3 ether;
```

**Why it stops the exploit.** The harm is the over-mint: an NFT held for 10 days claims `10 * 10 ARK = 100 ARK` while the specified amount is `10 * 3 ARK = 30 ARK`, and the extra 70 ARK is transferred to the holder. With the fix the same claim mints 30 ARK. The run's check that it got 100 ARK (`require(minted == 100 ether, "minted")`) reverts with `minted`, the whole run is rolled back, and the holder is not paid the 70 ARK excess. Replaying the same 10-day claim after the revert, `lastReward` is 30 ARK and a transfer of 70 ARK reverts with `bal`.

**Provenance.** Zokyo's recommendation: apply the correct value to `BASE_REWARD`. The requirements set the minimum tier at 3 ARK/day; the constant was 10. The [report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-02-27-CWBC.md) records no later fix commit for this finding. The patch changes only that constant.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56421-value-of-base-reward-state-variable-is-incorrect-zokyo-none.sol](patch/src/test/56421-value-of-base-reward-state-variable-is-incorrect-zokyo-none.sol); [test/56421-value-of-base-reward-state-variable-is-incorrect-zokyo-none_patch.sol](test/56421-value-of-base-reward-state-variable-is-incorrect-zokyo-none_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_base_reward_overpays` (control, original code) | PASS: 10 days mint 100 ARK, spec 30 ARK, 70 ARK excess paid to the holder |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `minted`; replayed claim mints 30 ARK, holder unpaid, transfer of 70 ARK reverts `bal` |
| `test_patched_claimPaysThreePerDay` (functionality) | PASS: 10 days mint 30 ARK, 10 ARK transfers, a same-day second claim mints 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed constant. "Go to the fix" stops on the `claimReward` multiply that now uses 3 ARK per day.

## References

- AuditVault finding 56421
- Report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-02-27-CWBC.md
