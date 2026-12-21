# Onchain Heroes — a Mythical weapon never mints weapon shards

> **Vulnerability classes:** vuln/logic/reward-calculation

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/61819-h-02-hero-owner-with-mythical-weapon-can-never-receive-weapo_exp.sol](test/61819-h-02-hero-owner-with-mythical-weapon-can-never-receive-weapo_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61819-h-02-hero-owner-with-mythical-weapon-can-never-receive-weapo.md -->
<!-- date: 2025-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a hero with a Mythical weapon is minted **0** shards while **2** are owed |
| **Protocol** | Onchain Heroes, Season 2 Phase 2 `Dragma` |
| **Vulnerable code** | `_calculateBonusRewards` reads `WEAPON_SHARD_TABLE >> (rarity * 8)` |
| **Bug class** | Packed rarity table has no byte for Mythical (rarity 6) |
| **Finding** | Shieldify — Onchain Heroes S2 Phase 2, July 2025 · id 61819 |
| **Report** | [OnchainHeroes-S2(Phase2)-Security-Review.md](https://github.com/shieldify-security/audits-portfolio-md/blob/main/OnchainHeroes-S2(Phase2)-Security-Review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/61819-h-02-hero-owner-with-mythical-weapon-can-never-receive-weapo.md) |
| **Status** | Acknowledged and fixed by extending the table. Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`WEAPON_SHARD_TABLE` is `0xD282321E140A`, 48 bits, six rarity bytes. Mythical weapons are rarity 6. The reward function shifts the table by `6 * 8` bits, the masked byte is 0, and the hero is minted nothing.

The published Mythic coefficient is 210 (`0xD2`). Written into a 56-bit table it is `0xD2D282321E140A`. At zone 3 that chance is 2,100, so **2** shards are guaranteed. With request id 0 and random 0 the leftover roll is 117 and does not add a third shard. **N = 2.** The Mythical claim returns **0**. A Legendary hero, rarity 5, reads byte 210 from the same short table and is paid **2**.

## The vulnerable code

```solidity
uint256 weaponShardChance = (((WEAPON_SHARD_TABLE >> (rarity * 8)) & 0xff) * (25 + (zone * 25))) / 10;

uint256 guaranteedMint = weaponShardChance / 1000;

if (weaponShardChance != 0) {
    uint256 chance = weaponShardChance - (guaranteedMint * 1000);
    randomNumber_ = uint256(keccak256(abi.encode(randomNumber_, requestId)));
    if ((randomNumber_ % 1000) < chance) {
        guaranteedMint += 1;
    }
}
if (guaranteedMint > 0) {
    items.mint(hero.owner, 1, guaranteedMint);
}
```

`WEAPON_SHARD_TABLE` is `0xD282321E140A`. The shift for rarity 6 is the line above it marked `@> VULN`. The fix is a 56-bit constant, `0xD2D282321E140A`, so rarity 6 reads `0xD2`.

## Root cause

The packed word was sized for rarities 0 through 5. Rarity 6 shifts past every defined byte. `weaponShardChance` is 0, `guaranteedMint` is 0, and the random branch is skipped, so `items.mint` never runs.

## Preconditions

- The hero's weapon rarity is 6.
- Zone is 3, where byte 210 becomes exactly 2 guaranteed shards.
- The claim uses request id 0 and random 0, so the 100-unit remainder does not add a bonus shard.

## Attack walkthrough

1. Equip hero 1 with a Mythical weapon in zone 3.
2. Claim bonus rewards. The table shift produces byte 0. The mint amount is 0. The hero's balance stays 0.
3. The 56-bit table, same zone and same random, owes 2 shards.
4. Equip hero 2 with a Legendary weapon, rarity 5, in the same zone. That claim mints 2 shards. The short table still works for rarities 0-5.

Control: the same claim against `0xD2D282321E140A` mints **2** shards to the Mythical hero.

## Diagrams

```mermaid
flowchart TD
  A["Hero equips Mythical rarity 6 in zone 3"] --> B["Shift the 48-bit shard table by 48 bits"]
  B --> C["Shard byte is 0 so the chance is 0"]
  C --> D["guaranteedMint is 0 and mint is skipped"]
  D --> E["Hero balance stays 0"]
  E --> F["56-bit table with byte 210 owes 2 shards"]
```

## Impact

The Mythical hero is paid **0** weapon shards on a claim that owes **2**. Players who hold the rarest weapon receive nothing from this path. A Legendary hero in the same zone is paid the **2** shards the Mythical hero was denied.

## Remediation

Extend `WEAPON_SHARD_TABLE` from 48 bits to 56 and store the Mythic coefficient in the new byte. With `0xD2` in that byte, zone 3 pays 2 shards before the remainder roll.

## Sources

- [AuditVault finding 61819](https://github.com/Auditware/AuditVault/blob/main/findings/61819-h-02-hero-owner-with-mythical-weapon-can-never-receive-weapo.md)
- [Shieldify Onchain Heroes S2 Phase 2 review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/OnchainHeroes-S2(Phase2)-Security-Review.md)
- Vulnerable function: [Dragma.sol at 6bc8f2a](https://github.com/onchain-heroes/och-contracts/blob/6bc8f2a5782b8f92a32cae10cdf42a3887028e1d/src/Dragma/Dragma.sol#L608)

### Taxonomy

- `severity/high`
- `vuln/logic/reward-calculation`

## Fix

**Extend WEAPON_SHARD_TABLE so Mythical rarity 6 reads byte 0xD2.** `WEAPON_SHARD_TABLE` grows from 48 bits to 56 and stores `0xD2` for rarity 6. A Mythical claim in zone 3 now computes chance 2,100 and mints 2 shards instead of 0. Storage layout and the claim interface are unchanged.

```diff
 contract Dragma {
-    uint256 public constant WEAPON_SHARD_TABLE = 0xD282321E140A;
+    uint256 public constant WEAPON_SHARD_TABLE = 0xD2D282321E140A; // FIX: 56-bit table, Mythic byte 0xD2
```

**Why it stops the exploit.** The run equips a Mythical weapon (rarity 6) in zone 3 and claims bonus shards. On the original 48-bit table that shift produced byte 0, `guaranteedMint` was 0, and the hero was paid 0 while 2 were owed. With `0xD2` in the new byte the same claim mints 2. The run's check that the claim returned 0 (`require(claimed == 0)`) reverts with `mythical claim was not zero`, the whole run is rolled back, and a fresh Mythical claim on the patched Dragma pays 2 shards.

**Provenance.** Shieldify H-02 recommends expanding `WEAPON_SHARD_TABLE` from 48 bits to 56 so rarity 6 has a byte ([report](https://github.com/shieldify-security/audits-portfolio-md/blob/main/OnchainHeroes-S2(Phase2)-Security-Review.md)). The team marked the finding Fixed and the report lists fixes-review commit `88dd42b03b5fa041e3b84a0bb93248041c538580`, but `onchain-heroes/och-contracts` is not publicly reachable, so the shipped constant could not be read. The new Mythic byte is `0xD2` (210): the published Head-zone Mythic weapon-shard rate is 210% ([Battle: Dragma](https://docs.onchainheroes.xyz/archive/season-2-dragma/phase-2-dragma/battle-dragma)), and this PoC's `DragmaFixed` control already uses `0xD2D282321E140A`. Rarities 0-5 keep the bytes of the vulnerable 48-bit table.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61819-h-02-hero-owner-with-mythical-weapon-can-never-receive-weapo.sol](patch/src/test/61819-h-02-hero-owner-with-mythical-weapon-can-never-receive-weapo.sol); [test/61819-h-02-hero-owner-with-mythical-weapon-can-never-receive-weapo_patch.sol](test/61819-h-02-hero-owner-with-mythical-weapon-can-never-receive-weapo_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_mythical_hero_is_paid_zero` (control, original code) | PASS: Mythical claim returns 0, 2 shards owed, Legendary claim still pays 2 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `mythical claim was not zero`; a fresh Mythical claim pays 2 |
| `test_patched_mythicalAndLowerRaritiesStillPay` (functionality) | PASS: Mythical and Legendary zone-3 claims each pay 2; rarities 0-5 keep the original table bytes |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed table. "Go to the fix" stops on the shift that now reads Mythic byte `0xD2`.
