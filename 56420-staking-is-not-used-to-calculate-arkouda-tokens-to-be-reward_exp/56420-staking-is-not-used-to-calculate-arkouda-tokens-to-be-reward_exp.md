# CWBC — Arkouda rewards use days held and ignore `stakeCBWC`

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/missing-check · vuln/logic/wrong-condition
>
> **Reproduction:** Local Foundry reproduction. An unstaked NFT is paid the same 100 ARK as a staked one. No fork. Trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56420-staking-is-not-used-to-calculate-arkouda-tokens-to-be-reward.md -->
<!-- date: 2022-02 -->

## Root cause

`stakeCBWC` sets `staked[id]`. `claimReward` reads that flag into `ignoredStakeFlag` and then does not use it. The mint is `daysHeld * BASE_REWARD` for any owner. Rewards have already started (`rewardGenerationStartTime = 1`), so this is not the pre-start claim.

An NFT acquired at timestamp 1, claimed in the block at `1 + 10 days`, mints 100 ARK whether or not it was staked. The unstaked mint is 100 ARK that a staking-gated claim would not pay.

```solidity
ignoredStakeFlag = staked[tokenId] ? 1 : 0;
// @> VULN:
lastReward = daysHeld * BASE_REWARD;
```

`run()` does not warp. The block timestamp is fixed for the transaction.

## Attack path

```mermaid
flowchart TD
    A["Token 1 is minted and never staked"] --> B["claimReward reads staked as false"]
    B --> C["Formula uses only days held"]
    C --> D["100 ARK is minted to the unstaked owner"]
    D --> E["Token 2 is staked and paid the same 100 ARK"]
```

## PoC

Unstaked mint and staked mint are both 100 ARK. `stakeCalls` is 1, and it happens after token 1 was paid. The unstaked 100 ARK is transferred to the holder.

The fixed claim reverts with `"not staked"` for an unstaked id and still pays a staked id.

```bash
cd 56420-staking-is-not-used-to-calculate-arkouda-tokens-to-be-reward_exp
forge test -vv
```

## Remediation

Require `staked[tokenId]` before computing the reward, and size the reward from the stake rather than from days held alone.

## Fix

**Require the NFT to be staked before claimReward mints Arkouda.** `claimReward` now checks `staked[tokenId]` after the holder check. Storage layout and the external interface are unchanged. The shipped Arkouda gates `claimRewards` with `isTokenOwner`, which requires `tokenOwner[id] == msg.sender` ([verified source](https://etherscan.io/address/0xaB84Ad4586EaE34B1849d790B51eF4Cd0CA58e65#code)). This reduction records the stake as `staked[tokenId]` and leaves `ownerOf` with the holder, so the same gate is `require(staked[tokenId], "not staked")`.

```diff
     function claimReward(uint256 tokenId) external {
         require(ownerOf[tokenId] == msg.sender, "holder");
+        require(staked[tokenId], "not staked");
         require(rewardGenerationStartTime != 0, "not started");
         require(block.timestamp >= rewardGenerationStartTime, "before start");
```

**Why it stops the exploit.** Token 1 is minted and never staked. `claimReward(1)` still passes the holder check, then reverts with `not staked`. The `10 * 10 ARK` mint does not run, `run()` reverts, and the holder is paid 0 ARK instead of 100 ARK. A holder who calls `stakeCBWC` still mints 100 ARK after 10 days.

**Provenance.** Zokyo recommended adding a staking contract and reimplementing Arkouda minting ([report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-02-27-CWBC.md)). The verified deployment uses staking as the claim gate and starts `lastUpdate` at `stakeCBWC`. This patch adopts that gate on the reduction's `staked` flag. Accrual stays `daysHeld * BASE_REWARD`, which is the formula the PoC's staked path already uses. The existing `ArkoudaFixed` control uses the same `not staked` check.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56420-staking-is-not-used-to-calculate-arkouda-tokens-to-be-reward.sol](patch/src/test/56420-staking-is-not-used-to-calculate-arkouda-tokens-to-be-reward.sol); [test/56420-staking-is-not-used-to-calculate-arkouda-tokens-to-be-reward_patch.sol](test/56420-staking-is-not-used-to-calculate-arkouda-tokens-to-be-reward_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unstaked_holder_is_paid` (control, original code) | PASS: unstaked mint 100 ARK, staked mint the same 100 ARK |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `not staked`; holder balance 0, `totalSupply` 0 |
| `test_patched_stakedHolderStillPaid` (functionality) | PASS: unstaked claim reverts; after `stakeCBWC`, claim mints 100 ARK |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the `staked[tokenId]` check that now reverts.

## References

- AuditVault finding 56420
- Report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-02-27-CWBC.md
