# Onchain Heroes — bronze gacha is never minted

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/wrong-condition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61818-h-01-hero-owner-can-never-receive-bronze-tier-gacha-tokens-s.md -->
<!-- date: 2025-07 -->

## Key info

| | |
|---|---|
| **Protocol** | Onchain Heroes |
| **Finding** | Shieldify H-01, AuditVault 61818 |
| **Vulnerable code** | `Dragma._calculateBonusRewards` |
| **Harm** | The bronze claim pays 0. The four-tier loop owes 1 bronze token. |
| **Chain** | local synthetic |

## TL;DR

`BONUS_REWARD_TABLE` packs four tiers. Bronze is bits 24-31. The loop is `i < 3`, so that byte is never read. With rarity 0, zone 6, and bronze byte 255, the chance is 4462. `keccak256(abi.encode(0, 0)) % 10000` is 4117, which would hit bronze and cannot hit the three zero bytes. The claim returns token id 0 and the hero balance stays 0. N = 1. The control uses `i < 4` and mints that 1 bronze token.

## The vulnerable code

```solidity
randomNumber_ = uint256(keccak256(abi.encode(randomNumber_, requestId)));
// @> VULN: i < 3 never reads the bronze byte in bits 24-31
for (uint256 i = 0; i < 3; i++) {
    uint256 chance = (((rewards >> (i * 8)) & 0xff) * (25 + (zone * 25))) / 10;
    if ((randomNumber_ % 10000) < chance) {
        gachaTokenId = (4 - i);
        items.mint(hero.owner, gachaTokenId, 1);
        break;
    }
}
```

The fix is `i < 4`.

## Root cause

Token id `4 - i` for `i == 3` is bronze id 1, and that iteration is outside the loop. The table byte for bronze is live. The loop never loads it.

## Preconditions

Rarity 0, zone 6, request id 0, random 0. The packed word is `255 << 24`. One block. No warp.

## Attack walkthrough

1. The hero is stored at rarity 0 and zone 6.
2. `claimBonus(1, 0, 0)` hashes the roll to a value whose modulo 10000 is 4117.
3. The loop reads three zero bytes. None of them beat the roll.
4. The returned token id is 0. The hero's bronze balance is 0.
5. The same inputs walked with `i < 4` owe token id 1, which is N = 1.

## Diagrams

```mermaid
flowchart TD
    A["Hero rarity 0 zone 6 and bronze byte 255"] --> B["Roll modulo 10000 is 4117"]
    B --> C["VULN: loop stops at i less than 3"]
    C --> D["Bronze chance 4462 is never tested"]
    D --> E["Claim returns 0 while 1 bronze token is owed"]
```

## Impact

The hero is minted 0 bronze tokens. The four-tier loop owes 1. The control mints that 1 token to the hero.

## Remediation

Change the loop bound from `i < 3` to `i < 4` so bits 24-31 are read.

## Fix

**Read the bronze byte by walking all four gacha tiers.** `_calculateBonusRewards` now loops `i < 4`, so bits 24-31 of `BONUS_REWARD_TABLE` are tested. Storage layout and the external interface are unchanged. `DragmaFixed` in the same file is left as the original control.

```diff
             randomNumber_ = uint256(keccak256(abi.encode(randomNumber_, requestId)));
-            // @> VULN: i < 3 never reads the bronze byte in bits 24-31
-            for (uint256 i = 0; i < 3; i++) {
+            // FIX: i < 4 reads the bronze byte in bits 24-31
+            for (uint256 i = 0; i < 4; i++) {
                 uint256 chance = (((rewards >> (i * 8)) & 0xff) * (25 + (zone * 25))) / 10;
```

**Why it stops the exploit.** The harm is the unpaid bronze: rarity 0, zone 6, bronze byte 255, roll 4117, chance 4462. With `i < 3` the loop never loads that byte, `claimBonus` returns 0 and the hero balance stays 0. With `i < 4` the fourth iteration hits, `claimBonus` returns token id 1 and mints 1 bronze. The PoC's `require(claimed == 0, "bronze claim was not zero")` then reverts, and `run()` is rolled back.

**Provenance.** Shieldify H-01 recommends changing the loop bound from `i < 3` to `i < 4` ([report](https://github.com/shieldify-security/audits-portfolio-md/blob/main/OnchainHeroes-S2(Phase2)-Security-Review.md)). The report marks the finding Fixed and lists fixes-review commit `88dd42b03b5fa041e3b84a0bb93248041c538580`. The `och-contracts` repository is not public and the Abstract explorer no longer serves the Dragma source, so the shipped diff could not be checked. This patch applies the recommendation to the PoC's `Dragma`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61818-h-01-hero-owner-can-never-receive-bronze-tier-gacha-tokens-s.sol](patch/src/test/61818-h-01-hero-owner-can-never-receive-bronze-tier-gacha-tokens-s.sol); [test/61818-h-01-hero-owner-can-never-receive-bronze-tier-gacha-tokens-s_patch.sol](test/61818-h-01-hero-owner-can-never-receive-bronze-tier-gacha-tokens-s_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_bronze_claim_is_zero` (control, original code) | PASS: claimed 0, owed 1, hero balance 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `bronze claim was not zero`; the same `Dragma` then pays 1 bronze |
| `test_patched_claimPaysBronze` (functionality) | PASS: honest `claimBonus(1, 0, 0)` returns 1 and mints 1 bronze to the hero |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed loop. "Go to the fix" stops on the fourth iteration that reads the bronze byte.

## How to reproduce

```bash
cd 61818-h-01-hero-owner-can-never-receive-bronze-tier-gacha-tokens-s_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61818-h-01-hero-owner-can-never-receive-bronze-tier-gacha-tokens-s.md
- Shieldify report: https://github.com/shieldify-security/audits-portfolio-md/blob/main/OnchainHeroes-S2(Phase2)-Security-Review.md
- Source: https://github.com/onchain-heroes/och-contracts/blob/6bc8f2a5782b8f92a32cae10cdf42a3887028e1d/src/Dragma/Dragma.sol#L569
- The loop bound `i < 3` is the line quoted in the finding. This is not the Mythical weapon-shard bug.
