# TraitForge generation count reset lets forged entities bypass the cap

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/logic/state-update · vuln/input-validation/boundary
> **Reproduction:** local synthetic Foundry test; [output.txt](output.txt) and [test source](test/37918-h-04-generation-mint-count-reset-forged-token-cap-bypass-code4rena.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37918-h-04-number-of-entities-in-generation-can-surpass-the-10k-nu.md -->
<!-- date: 2024-07 -->

## Key info

| | |
|---|---|
| **Loss** | The per-generation entity cap is bypassed; forged entities are omitted from the next generation's counter, breaking TraitForge's supply/economy invariant. |
| **Vulnerable contract** | `TraitForgeNft._incrementGeneration()` |
| **Attacker EOA** | Any caller that forges an entity immediately before a generation rollover. |
| **Attack contract** | `Exploit` (local synthetic harness) |
| **Attack tx** | `Exploit.run()` — one forged entity plus six mints. |
| **Chain / block / date** | Local synthetic chain · block `0` · 2024-07 report |
| **Compiler** | `solc ^0.8.24` |
| **Bug class** | State-update/accounting reset of a pre-minted next-generation entity. |

## TL;DR

`forge()` can create an entity assigned to the next generation and increment
that generation's counter before the generation is active. When the current
generation reaches its cap, `_incrementGeneration()` advances the generation
and executes `generationMintCounts[currentGeneration] = 0`. The reset erases
the forged entity from accounting. Three ordinary mints then fit in generation
2 even though one entity was already there: four entities occupy a three-slot
generation.

## The vulnerable code

The finding blames this reset in `TraitForgeNft._incrementGeneration`:

```solidity
function _incrementGeneration() private {
    require(
        generationMintCounts[currentGeneration] >= maxTokensPerGen,
        'Generation limit not yet reached'
    );
    currentGeneration++;
    generationMintCounts[currentGeneration] = 0; // @> VULN
}
```

The recommended fix is to preserve the existing count (or explicitly account
for forged entities) rather than overwrite it with zero.

## Root cause and preconditions

The counter is treated as if only `mintToken()` can create an entity. The
forging path violates that assumption by recording a next-generation entity
first; the rollover then destroys that state. A caller only needs the normal
forge permission and a generation close to its mint cap.

## Attack walkthrough

1. Generation 1 is active; `forge()` creates token 1 in generation 2 and
   records `generationMintCounts[2] = 1`.
2. Three regular mints fill generation 1. The rollover advances to generation
   2 and resets its counter to zero (the blamed line).
3. Three more regular mints are accepted in generation 2. The accounting
   counter reaches its cap, but `generationEntityCounts[2]` is four: token 1
   plus the three regular mints.
4. `Exploit.run()` asserts `generationEntityCounts[2] > maxTokensPerGen`,
   demonstrating a cap breach without relying on a fork or fabricated profit.

## Diagrams

```mermaid
sequenceDiagram
    participant F as Forge caller
    participant N as TraitForgeNft
    F->>N: forge() while generation 1 is active
    N->>N: record entity in generation 2 count2 equals 1
    F->>N: mintToken() x3
    N->>N: generation 1 reaches cap
    N->>N: currentGeneration++
    N->>N: VULN reset count2 to zero
    F->>N: mintToken() x3 in generation 2
    Note over N: four entities exist in a three-slot generation
```

## Impact and remediation

The protocol's core per-generation supply invariant is false. Depending on
the real 10,000-entity scale, forged entities can make a generation exceed its
cap and invalidate rarity/economic assumptions. Preserve the pre-existing
counter during rollover, or reject/queue forged entities until the target
generation is active.

## Fix

**Keep the new generation's mint count when the generation rolls over.** `_incrementGeneration()`
no longer writes `generationMintCounts[currentGeneration] = 0`; a comment takes the place of that
line. Nothing else changes: the storage layout, the interface, `mintToken()` and `forge()` are as
before.

```diff
         currentGeneration++;
-        generationMintCounts[currentGeneration] = 0; // @> VULN: resets pre-forged entities from the next generation
+        // FIX: no reset; generationMintCounts[currentGeneration] keeps the entities already forged into it
```

**Why it stops the exploit.** The attack relies on the rollover wiping the count of the token
forged into generation 2. With the fix, `generationMintCounts[2]` is still 1 after generation 1
fills, so only two more ordinary mints fit before generation 2 closes. The exploit's check that the
counter was wiped (`require(nft.generationMintCounts(2) == 0, 'counter was not reset')`) reverts and
the whole run rolls back: no token is minted. Running the same sequence (one forge, six mints)
without the exploit's checks, generation 2 ends with 3 entities, the forged one included, and the
sixth mint goes to generation 3.

**Provenance.** The Code4rena finding's recommendation
([issue #219](https://github.com/code-423n4/2024-07-traitforge-findings/issues/219)): do not reset
the `genMintCount` of the generation. TraitForge confirmed the issue; neither the report nor the
issue links a fix commit. In this reduction `forge()` itself has no cap check, so forging several
entities into a generation before it opens can still fill it past the cap; the finding and this
patch cover only the reset.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37918-h-04-generation-mint-count-reset-forged-token-cap-bypass-code4rena.sol](patch/src/test/37918-h-04-generation-mint-count-reset-forged-token-cap-bypass-code4rena.sol);
[test/37918-h-04-generation-mint-count-reset-forged-token-cap-bypass-code4rena_patch.sol](test/37918-h-04-generation-mint-count-reset-forged-token-cap-bypass-code4rena_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_forgedEntityIsDroppedByGenerationRollover` (control, original code) | PASS: generation 2 holds 4 entities against a cap of 3 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `counter was not reset`; 0 tokens minted, generation 2 empty |
| `test_patched_forgedEntityCountsTowardCap` (functionality) | PASS: forge + six mints, the rollover keeps generation 2's count at 1, generation 2 ends with 3 entities, the sixth mint is generation 3 |
| `test_patched_mintingRollsOverAtCap` (functionality) | PASS: seven plain mints give generations of 3, 3 and 1 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the rollover, which now advances the
generation and leaves its count alone.

## How to reproduce

```bash
cd 37918-h-04-generation-mint-count-reset-forged-token-cap-bypass-code4rena_exp
forge test -vvvvv
```

The synthetic uses three slots instead of 10,000 to keep browser replay small;
the vulnerable state transition is unchanged.

## Sources

- [AuditVault finding #37918](https://github.com/Auditware/AuditVault/blob/main/findings/37918-h-04-number-of-entities-in-generation-can-surpass-the-10k-nu.md)
- [Code4rena TraitForge report](https://code4rena.com/reports/2024-07-traitforge)
- Reduced source: the finding's quoted `TraitForgeNft._incrementGeneration` and forging behavior.

*Reference: Code4rena TraitForge 2024-07, finding [#37918](https://code4rena.com/reports/2024-07-traitforge).* 
