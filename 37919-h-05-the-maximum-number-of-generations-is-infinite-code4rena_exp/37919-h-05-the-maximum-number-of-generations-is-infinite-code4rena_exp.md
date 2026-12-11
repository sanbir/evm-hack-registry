# TraitForge — the maximum number of generations is infinite

> **Vulnerability classes:** vuln/logic/missing-bounds-check · vuln/access-control/insufficient-guard · vuln/tokenomics/supply-cap-breach

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/37919-h-05-the-maximum-number-of-generations-is-infinite-code4rena_exp.sol](test/37919-h-05-the-maximum-number-of-generations-is-infinite-code4rena_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37919-h-05-the-maximum-number-of-generations-is-infinite-code4rena.md -->
<!-- date: 2024-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — `TraitForgeNft` should cap total supply at `maxGeneration x maxTokensPerGen` NFTs, but `_incrementGeneration` never checks the new generation against `maxGeneration`, so the "cap" rolls over into a new, uncapped generation forever |
| **Protocol** | [TraitForge](https://github.com/code-423n4/2024-07-traitforge) — generative-trait NFT protocol |
| **Vulnerable code** | `TraitForgeNft._incrementGeneration` |
| **Bug class** | Missing bounds check: the generation counter is incremented with no upper-bound guard |
| **Finding** | Code4rena — TraitForge, 2024-07 · #37919 · [H-05] · reporter **inzinko** |
| **Report** | [code4rena.com/reports/2024-07-traitforge](https://code4rena.com/reports/2024-07-traitforge) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/37919-h-05-the-maximum-number-of-generations-is-infinite-code4rena.md) |
| **Status** | Audit finding — caught in review (not exploited on-chain), sponsor-confirmed. Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The real
`TraitForgeNft` sits inside a larger system (entropy generator, entity forging,
airdrop, whitelist minting); the PoC keeps the vulnerable
`_incrementGeneration` verbatim and reduces everything else to the minimal
mint/generation bookkeeping the bug needs.

---

## TL;DR

1. `TraitForgeNft` is meant to cap total supply at `maxGeneration` generations
   of `maxTokensPerGen` NFTs each (real protocol: 10 x 10,000 = 100,000).
2. Filling a generation's mint count calls `_incrementGeneration`, which
   re-checks the CURRENT generation's cap, then does `currentGeneration++`
   **unconditionally** — there is no check that the new value stays
   `<= maxGeneration`.
3. The instant the intended last generation fills up, the very next mint
   silently opens **generation N+1**, which has its own fresh
   `maxTokensPerGen` allowance and no memory of ever having "reached the max".
4. This repeats forever: every time a generation fills, a brand-new uncapped
   one opens. The finding's own PoC mints 110,000 NFTs against an advertised
   maximum of 100,000, twelve generations deep.
5. **Harm:** the protocol's advertised fixed maximum supply is not enforced
   anywhere in the contract — anyone willing to pay the (rising) mint price
   can mint without limit, diluting the fixed-supply guarantee every holder
   and buyer relied on.

---

## The vulnerable code

`TraitForgeNft.sol::_incrementGeneration` (verbatim):

```solidity
function _incrementGeneration() private {
    require(
      generationMintCounts[currentGeneration] >= maxTokensPerGen,
      'Generation limit not yet reached'
    );
    currentGeneration++;
    generationMintCounts[currentGeneration] = 0;
    priceIncrement = priceIncrement + priceIncrementByGen;
    entropyGenerator.initializeAlphaIndices();
    emit GenerationIncremented(currentGeneration);
}
```

The recommended fix, per the finding:

```diff
  function _incrementGeneration() private {
    require(
      generationMintCounts[currentGeneration] >= maxTokensPerGen,
      'Generation limit not yet reached'
    );
    currentGeneration++;
+   require(currentGeneration <= maxGeneration,
+    'Maximum generation reached'
+   );
    generationMintCounts[currentGeneration] = 0;
    ...
  }
```

---

## Root cause

`_incrementGeneration` validates the **precondition** for rolling over (the
current generation's mint count reached its cap) but never validates the
**postcondition** (the new generation must not exceed `maxGeneration`). The
two checks look similar but protect different things — the missing one is
exactly the check that would have made "maximum 10 generations" true.

## Preconditions

- None beyond ordinary usage: any user who mints enough tokens to fill the
  last intended generation automatically triggers the rollover into an
  unbounded new one. No special privilege or attacker setup required.

## Attack walkthrough

From [output.txt](output.txt), using a reduced scale (`maxGeneration = 3`,
`maxTokensPerGen = 2`, intended max supply = 6 — the real protocol uses
10 x 10,000 = 100,000; the bug and its mechanism are identical at any scale):

1. **Control** — minting up to one short of the intended max supply keeps
   `currentGeneration` within `[1, maxGeneration]`, exactly as designed.
2. Minting the intended max supply's **last** token triggers
   `_incrementGeneration` one time too many: `currentGeneration` becomes
   `maxGeneration + 1` (4) with **no revert** — the "maximum" has already
   been silently exceeded.
3. **HARM:** minting continues into this new, uncapped generation. An
   additional `maxTokensPerGen` (2) tokens are minted that should never have
   existed, bringing total supply to 8 against the advertised maximum of 6.
4. Nothing in the contract stops a further mint from repeating this
   indefinitely — the "10 generation" cap the protocol advertises is not a
   ceiling at all.

## Diagrams

```mermaid
flowchart TD
    A["Generations 1..maxGeneration fill via normal minting"] --> B["Last mint hits generationMintCounts[maxGeneration] >= maxTokensPerGen"]
    B --> C["_incrementGeneration(): currentGeneration++"]
    C --> D{"currentGeneration <= maxGeneration checked?"}
    D -- "NO check exists" --> E["currentGeneration = maxGeneration + 1 (uncapped, no revert)"]
    E --> F["New generation has its own fresh maxTokensPerGen allowance"]
    F --> G["Minting continues past the advertised maximum supply"]
    G --> B
```

```mermaid
sequenceDiagram
    participant U as Any minter
    participant NFT as TraitForgeNft
    U->>NFT: mintToken() x (maxGeneration * maxTokensPerGen)
    Note over NFT: fills generations 1..maxGeneration as intended
    NFT->>NFT: _incrementGeneration() on the last fill
    Note over NFT: currentGeneration++ with NO cap check
    Note over NFT: currentGeneration = maxGeneration + 1
    U->>NFT: mintToken() x maxTokensPerGen (more)
    Note over U,NFT: supply now exceeds the advertised maximum, and keeps growing
```

## Impact

- The protocol's advertised, fixed maximum NFT supply
  (`maxGeneration x maxTokensPerGen`) is not actually enforced — anyone can
  keep minting past it as long as they pay the (increasing) mint price.
- This dilutes the scarcity/rarity guarantees every buyer and holder relied
  on, undermines the tokenomics model built around a capped generational
  structure, and — if noticed — destroys trust in the protocol's stated
  supply limits.
- Because each new generation resets its own per-generation counter and
  price-increment schedule, the dilution is unbounded and repeats forever,
  not a one-time overshoot.

## Remediation

Add the missing postcondition check immediately after the increment, exactly
as the finding recommends:

```solidity
currentGeneration++;
require(currentGeneration <= maxGeneration, 'Maximum generation reached');
```

## Fix

**Stop opening generations past maxGeneration.** `_incrementGeneration()` now refuses to move past
`maxGeneration`, and `mintToken()` rolls the generation over at the start of a mint, only when the
token about to be minted needs a new generation. This is the fix TraitForge shipped in its
post-audit `TraitForgeNft` ([traitforge-contracts commit afb4a4c](https://github.com/TraitForge/traitforge-contracts/blob/afb4a4c9150a969850e0acc3118b602693d42274/contracts/TraitForgeNft.sol),
still on `main`): a cap check before `currentGeneration++` and the rollover at the start of
`mintToken`. No state variables, events or function signatures change.

```diff
     function mintToken() external {
+        // FIX: roll over BEFORE minting, only when this token needs a new generation
+        if (generationMintCounts[currentGeneration] >= maxTokensPerGen) {
+            _incrementGeneration();
+        }
         totalMinted++;
         uint256 tokenId = totalMinted;
         ownerOfToken[tokenId] = msg.sender;
 
         generationMintCounts[currentGeneration]++;
-
-        if (generationMintCounts[currentGeneration] >= maxTokensPerGen) {
-            _incrementGeneration();
-        }
     }
@@
             generationMintCounts[currentGeneration] >= maxTokensPerGen,
             'Generation limit not yet reached'
         );
-        currentGeneration++; // @> VULN: no check that currentGeneration <= maxGeneration
-        // FIX: require(currentGeneration <= maxGeneration, 'Maximum generation reached');
+        require(currentGeneration < maxGeneration, 'Maximum generation reached'); // FIX: no generation past the cap
+        currentGeneration++;
         generationMintCounts[currentGeneration] = 0;
         emit GenerationIncremented(currentGeneration);
     }
```

**Why it stops the exploit.** The attack relies on the mint that fills the last generation
also opening generation `maxGeneration + 1`, with a fresh allowance. With the fix the 6th mint
fills generation 3 and returns with `currentGeneration` still 3. A 7th mint would need
generation 4, and `_incrementGeneration` reverts with `Maximum generation reached`. In the
replayed attack the Exploit's own check `require(genAfterFill == maxGen + 1)` fails after the 6
intended mints (generation 3, not 4), so `run()` reverts with `cap not breached as expected`
and no token past the intended supply of 6 is minted.

**Provenance.** The finding recommends `require(currentGeneration <= maxGeneration)` right after
the increment. TraitForge instead checks `if (currentGeneration == maxGeneration) revert
TraitForgeNft__MaxGenerationReached();` before the increment, and its `mintToken` rolls over at
the start of a mint (as the audited `_mintInternal` already did). This PoC's reduced `mintToken`
rolls over at the end of the mint that fills a generation, so either check on its own would make
the last token of the last generation unmintable (total supply 5, not 6). The patch therefore
also moves the rollover to the start of `mintToken`, as in the shipped code. The guard is written
as `require(currentGeneration < maxGeneration, 'Maximum generation reached')`: the same condition
as the shipped check, with the finding's message. The Remediation section above quotes the
recommendation only; in this reduction it is not enough by itself.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37919-h-05-the-maximum-number-of-generations-is-infinite-code4rena.sol](patch/src/test/37919-h-05-the-maximum-number-of-generations-is-infinite-code4rena.sol);
[test/37919-h-05-the-maximum-number-of-generations-is-infinite-code4rena_patch.sol](test/37919-h-05-the-maximum-number-of-generations-is-infinite-code4rena_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_generationCap_isNotEnforced` (control, original code) | PASS: generation 4 after the 6 intended mints; 8 then 9 tokens minted against a cap of 6 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `cap not breached as expected`; generation 1, 0 tokens minted |
| `test_patched_supplyCappedAtMaxGeneration` (the harm, patched code) | PASS: 6 tokens minted, generation 3; the 7th mint reverts with `Maximum generation reached` |
| `test_patched_mintingFillsEveryGeneration` (functionality) | PASS: generations 1, 2 and 3 each fill with exactly 2 tokens, owned by the minter |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the rollover check of the 6th
mint, which no longer opens generation 4.

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/37919-h-05-the-maximum-number-of-generations-is-infinite-code4rena_exp
forge test -vvv
# Fully local — no fork, no RPC, no anvil_state required.
# Expected: both tests PASS:
#   test_mintingWithinCap_worksAsIntended  (control: minting up to the cap behaves as designed)
#   test_generationCap_isNotEnforced       (harm: cap is breached with no revert, supply keeps growing)
```

PoC source: [test/37919-h-05-the-maximum-number-of-generations-is-infinite-code4rena_exp.sol](test/37919-h-05-the-maximum-number-of-generations-is-infinite-code4rena_exp.sol)
— the verbatim vulnerable `_incrementGeneration`, reduced to a small scale
(`maxGeneration=3`, `maxTokensPerGen=2`) so the full breach-and-overmint
sequence is cheap to run and replay; the missing bounds check is identical
at the real protocol's 10 x 10,000 scale.

---

## Sources

- AuditVault finding: [37919-h-05-the-maximum-number-of-generations-is-infinite-code4rena.md](https://github.com/Auditware/AuditVault/blob/main/findings/37919-h-05-the-maximum-number-of-generations-is-infinite-code4rena.md)
- Original report: [code4rena.com/reports/2024-07-traitforge](https://code4rena.com/reports/2024-07-traitforge), finding [#217](https://github.com/code-423n4/2024-07-traitforge-findings/issues/217)
- Reduced source: quoted directly from the finding (`TraitForgeNft::_incrementGeneration`), repo [code-423n4/2024-07-traitforge](https://github.com/code-423n4/2024-07-traitforge)

## Taxonomy (AuditVault)

- `genome:` wrong-condition, ownership-transfer, access-roles
- `sector:` nft, token
- `severity:` high

---

*Reference: finding **#37919** [H-05] by **inzinko** in the [Code4rena TraitForge audit (Jul 2024)](https://code4rena.com/reports/2024-07-traitforge) · curated by [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/37919-h-05-the-maximum-number-of-generations-is-infinite-code4rena.md)*
