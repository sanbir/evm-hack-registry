# IntentX: minting xINTX updates reward token id 0 and the new stake takes 1,000

> **Vulnerability classes:** vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/59428-incorrect-reward-updates-upon-xintx-minting-quantstamp-inten.md -->
<!-- date: 2024-05 -->


`_stake` declares `uint256 _tokenId` and calls `_updateReward(_tokenId)` before assigning it, so the update runs on token id 0. The new xINTX position keeps `rewardDebt` of 0. An early staker deposits 100 INTX. 1,000 reward tokens are then notified. A later mint of another 100 INTX claims that entire 1,000 because its debt was never set to the accumulator.

```solidity
function _updateReward(uint256 tokenId) internal {
    updates += 1; // @> VULN: tokenId is 0 on mint
    rewardDebt[tokenId] = (staked[tokenId] * accRewardPerToken) / 1e18;
}
```

## Diagrams

```mermaid
flowchart TD
    A["Early staker mints xINTX for 100 INTX"] --> B["Reward update runs on token id 0"]
    B --> C["1,000 reward tokens are notified against that stake"]
    C --> D["Attacker mints a second xINTX"]
    D --> E["The new id still has reward debt 0"]
    E --> F["Claim pays the attacker the full 1,000"]
```

## Impact

The later minter receives 1,000 reward tokens. The staking contract's reward balance is 0, so the early staker cannot be paid. The fixed mint sets `rewardDebt` to the current accumulator after the stake is recorded. The later mint then claims 0 and the early staker claims the 1,000.

## Fix

**Checkpoint the newly minted xINTX id, not token id 0.** `_stake` now assigns the new id
(`++lastTokenId`) before using it, and sets that id's `rewardDebt` to its stake times the current
`accRewardPerToken` once the stake is recorded. Nothing else changes: the storage layout, the
external interface and `_updateReward`, `notifyReward` and `claim` are as before.

```diff
     function _stake(address who, uint256 amount) internal returns (uint256) {
-        uint256 _tokenId;
-        // uninitialized, so the update above settles token id 0
-        _updateReward(_tokenId);
-        _tokenId = ++lastTokenId;
+        // FIX: assign the new id (lastTokenId) before it is used; token id 0 is no longer touched
+        uint256 _tokenId = ++lastTokenId;
         ownerOf[_tokenId] = who;
         staked[_tokenId] = amount;
+        // FIX: checkpoint the new id at the current accumulator, so it is owed nothing yet
+        rewardDebt[_tokenId] = (amount * accRewardPerToken) / 1e18;
         totalStaked += amount;
         stakeToken.transferFrom(who, address(this), amount);
         return _tokenId;
```

**Why it stops the exploit.** The theft needs the second xINTX to start with a reward debt of 0
after 1,000 reward tokens have pushed `accRewardPerToken` to 10e18. With the fix, id 2 is
checkpointed at mint: `rewardDebt[2] = 100e18 * 10e18 / 1e18 = 1,000e18`, so a claim on it is owed
0. The PoC's own check `require(staking.rewardDebt(attackerId) == 0, "debt")` reverts with `debt`,
the whole run is rolled back and the attacker receives no reward tokens. Run step by step on the
patched contract, the later minter's claim pays 0 and the early staker claims the full 1,000.

**Provenance.** Quantstamp recommended passing `lastTokenId` to `_updateReward`. IntentX marked
the finding Fixed in commit `2a51fba4` ("Fixed using lastTokenId instead of _tokenId"). The
deployed `StakedINTX` implementation on Mantle
([verified source](https://mantlescan.xyz/address/0xf8be5779bf58b0cbf6db21feb8d5d89e4f65e9b6#code))
runs `lastTokenId++`, `_mint`, then `_updateReward(lastTokenId)`, which sets the new id's
`_rewardPerWeightPaid` to the current `rewardPerWeightStored` before its balance is set. The PoC
models the stake with a MasterChef-style `rewardDebt = staked * accumulator`, where settling an id
whose stake is still 0 would leave its debt at 0. The same checkpoint is therefore written in this
model's terms: the new id's debt is set from its stake and the current accumulator right after the
stake is recorded.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/59428-incorrect-reward-updates-upon-xintx-minting-quantstamp-inten.sol](patch/src/test/59428-incorrect-reward-updates-upon-xintx-minting-quantstamp-inten.sol);
[test/59428-incorrect-reward-updates-upon-xintx-minting-quantstamp-inten_patch.sol](test/59428-incorrect-reward-updates-upon-xintx-minting-quantstamp-inten_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_new_stake_takes_1000` (control, original code) | PASS: id 2 minted with debt 0, claims all 1,000 reward tokens |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `debt`; nothing stolen, no attacker position |
| `test_patched_laterMinterGetsNothingEarlyStakerKeepsReward` (functionality) | PASS: id 2 debt 1,000e18, its claim pays 0, the early staker claims 1,000; a later 1,000 reward is split 500/500 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `StakedINTX`. "Go to the fix" stops on the second mint's checkpoint,
which gives id 2 a 1,000 reward debt.

## PoC

```bash
cd 59428-incorrect-reward-updates-upon-xintx-minting-quantstamp-inten_exp
forge test -vv
```

