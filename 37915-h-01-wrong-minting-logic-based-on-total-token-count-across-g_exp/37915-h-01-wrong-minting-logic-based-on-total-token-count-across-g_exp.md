# TraitForge H-01 — wrong minting logic based on total token count across generations

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37915-h-01-wrong-minting-logic-based-on-total-token-count-across-g.md -->

**Severity:** High · **Source:** Code4rena *2024-07-traitforge* · AuditVault finding **#37915**

## Root cause

`TraitForgeNft.mintWithBudget` is meant to let a whitelisted user batch-mint as many
tokens as their budget affords, up to the current generation's cap. Its loop guard,
however, compares the **global** `_tokenIds` counter (total tokens minted across *all*
generations) against the *per-generation* cap `maxTokensPerGen`:

```solidity
// contracts/TraitForgeNft/TraitForgeNft.sol:215
while (budgetLeft >= mintPrice && _tokenIds < maxTokensPerGen) {
    _mintInternal(msg.sender, mintPrice);
    amountMinted++;
    budgetLeft -= mintPrice;
    mintPrice = calculateMintPrice();
}
```

Within generation 1 `_tokenIds == generationMintCounts[1]`, so the guard behaves. But
the moment generation 1 fills (`_tokenIds == maxTokensPerGen == 10_000`), `_tokenIds`
keeps growing forever while every new generation resets its own counter to zero. From
generation 2 onward the guard `_tokenIds < maxTokensPerGen` is **permanently false**, so
`mintWithBudget` enters its loop body **zero** times and refunds the entire budget —
even though the fresh generation has all 10,000 slots open. The correct guard is
`generationMintCounts[currentGeneration] < maxTokensPerGen`.

The bug is a permanent DoS of the batch-mint path in every generation after the first:
`mintToken` (which has no `_tokenIds` guard) still works, so the only way to mint in
generation 2+ is one token per transaction.

## What the PoC proves

Everything on the mint path is the **real, unmodified audited source**, compiled from
`code-423n4/2024-07-traitforge` @ `72077d0` with the project's real
OpenZeppelin contracts 4.9.3: `TraitForgeNft`, `EntropyGenerator`, `EntityForging`,
`Airdrop` and `NukeFund` are all deployed and wired exactly as in production
(EntropyGenerator/Airdrop ownership handed to the NFT; NukeFund receives the mint
proceeds).

`test/…_exp.sol`:

1. **Real mint path** — mints 3 generation-1 tokens and shows `_tokenIds` and
   `generationMintCounts[1]` move together.
2. **Compress history** — advances both counters to `maxTokensPerGen - 1` (9,999) via
   `vm.store` (equivalent to replaying the remaining real gen-1 mints; the on-chain
   trace stays readable). No contract code is modified.
3. **Real generation crossing** — two more real `mintToken` calls fill generation 1 and
   trigger the real `_incrementGeneration`, moving to generation 2 with
   `_tokenIds == 10_001`.
4. **Exploit** — a whitelisted user calls `mintWithBudget` with **1 ETH** (enough for
   ~198 generation-2 tokens). Result: **0 tokens minted, the full 1 ETH refunded**,
   `generationMintCounts[2]` untouched at 1 (9,999 slots still free).
5. **Control** — the same user's `mintToken` succeeds in generation 2, proving the
   generation is open and `mintWithBudget` alone is bricked.

Concrete harm asserted: **0 NFTs minted where a correct guard mints ≥ 198** for the same
1 ETH budget, with generation 2 fully open.

```mermaid
sequenceDiagram
    participant U as Whitelisted user
    participant NFT as TraitForgeNft
    Note over NFT: generation 1 filled<br/>_tokenIds = 10000, gen1 = 10000
    U->>NFT: mintToken() x2
    NFT->>NFT: _incrementGeneration()<br/>currentGeneration = 2, gen2 = 1, _tokenIds = 10001
    U->>NFT: mintWithBudget{1 ETH}()
    Note over NFT: guard _tokenIds(10001) < maxTokensPerGen(10000) == false
    NFT-->>U: 0 minted, 1 ETH refunded
    Note over NFT: generation 2 still has 9999 free slots
    U->>NFT: mintToken() (control)
    NFT-->>U: 1 token minted in gen 2 — batch path alone is bricked
```

## Fix

**Let mintWithBudget mint by the current generation's count, not the global token count.**
The `_tokenIds < maxTokensPerGen` condition is removed from `mintWithBudget`'s loop. The loop
now runs while the budget covers the price; whenever the current generation is full it calls
`_incrementGeneration()` and re-prices before the next mint (also once before the first mint).
Only `mintWithBudget` changes: no state variable, no other function and no external interface.
This is the `mintWithBudget` TraitForge shipped after the audit
([TraitForge/traitforge-contracts @ `790fa26`](https://github.com/TraitForge/traitforge-contracts/blob/790fa26669c442b21bc6041aa9eeee8bfd04d4c6/contracts/TraitForgeNft/TraitForgeNft.sol#L218-L248)).

```diff
   {
-    uint256 mintPrice = calculateMintPrice();
     uint256 amountMinted = 0;
     uint256 budgetLeft = msg.value;
 
-    while (budgetLeft >= mintPrice && _tokenIds < maxTokensPerGen) {
+    if (generationMintCounts[currentGeneration] >= maxTokensPerGen) {
+      _incrementGeneration();
+    }
+    uint256 mintPrice = calculateMintPrice();
+    while (budgetLeft >= mintPrice) {
+      if (generationMintCounts[currentGeneration] >= maxTokensPerGen) {
+        _incrementGeneration();
+        mintPrice = calculateMintPrice();
+      }
       _mintInternal(msg.sender, mintPrice);
       amountMinted++;
       budgetLeft -= mintPrice;
```

**Why it stops the exploit.** The bug was the loop guard: `_tokenIds` counts every token ever
minted, so once generation 1 is full it stays at or above `maxTokensPerGen` and the loop never
runs again. The patched loop no longer reads `_tokenIds`; the per-generation cap is enforced by
the generation roll-over, which is keyed on `generationMintCounts[currentGeneration]`. In the
Playground run (cap shrunk to 3, `_tokenIds` = 4 in generation 2) the same 20-token budget
(0.10059 ETH) now mints 19 tokens: 2 fill generation 2 and the rest continue through
generations 3 to 8 at their own prices, with 0.0047745 ETH (less than one more token) refunded.
The PoC's own check `require(gen2MintedByBudget == 0, "BUG NOT REPRODUCED: ...")` therefore
fails and `run()` reverts. On the full-size contract (cap 10,000) a user who sends 1 ETH in
generation 2 gets 140 tokens instead of 0. The original PoC's "≥ 198" is a flat-price estimate
(`1 ETH / price`); the price rises with every mint, so 1 ETH buys 140.

**Provenance.** TraitForge confirmed the finding
([code-423n4/2024-07-traitforge-findings#231](https://github.com/code-423n4/2024-07-traitforge-findings/issues/231)).
The audit recommended keeping the guard but on `generationMintCounts[currentGeneration] <= maxTokensPerGen`;
TraitForge's post-audit code instead drops the counter check and rolls the generation over inside
the loop, re-pricing so a token minted after the roll-over is charged the new generation's price
(`_mintInternal` would otherwise roll over itself but charge the price computed for the full
generation). The `mintWithBudget` body is copied from TraitForge's commit `790fa26`; only the
indentation of the inner `if` is normalised. Later TraitForge commits add a `minAmountMinted`
slippage argument, an event and batched fund distribution for other findings; those are not
applied. The patched copy re-points the NFT's four relative interface imports
(`./ITraitForgeNft.sol`, `../EntityForging/IEntityForging.sol`, `../EntropyGenerator/IEntropyGenerator.sol`,
`../Airdrop/IAirdrop.sol`) at the unchanged originals so it compiles from `patch/src` (as do the
matching imports of the patched synthetic file); those lines change no code.

**Verified with Foundry.** The patched NFT is
[patch/src/src/traitforge/contracts/TraitForgeNft/TraitForgeNft.sol](patch/src/src/traitforge/contracts/TraitForgeNft/TraitForgeNft.sol),
the patched synthetic file
[patch/src/test/37915-h-01-wrong-minting-logic-based-on-total-token-count-across-g.sol](patch/src/test/37915-h-01-wrong-minting-logic-based-on-total-token-count-across-g.sol),
and [test/37915-h-01-wrong-minting-logic-based-on-total-token-count-across-g_patch.sol](test/37915-h-01-wrong-minting-logic-based-on-total-token-count-across-g_patch.sol)
runs the same `Exploit` and the full-size contract against them.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `testMintWithBudgetBrickedFromGenerationTwo` (control, original code) | PASS: 1 ETH in generation 2 mints 0 tokens, the whole 1 ETH is refunded |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `BUG NOT REPRODUCED: mintWithBudget minted in generation 2`; replayed step by step, the 0.10059 ETH budget mints 19 tokens (generation 2 filled, up to generation 8), 0.0047745 ETH refunded |
| `test_patched_mintWithBudgetMintsInGenerationTwo` (full-size contract, the PoC's scenario) | PASS: 1 ETH in generation 2 mints 140 tokens, all in generation 2, exact change refunded |
| `test_patched_mintWithBudgetGenerationOne` (honest generation-1 batch) | PASS: 0.1 ETH mints 19 tokens at the rising price, exact change refunded, `_tokenIds` and the generation-1 count stay equal |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the new loop condition, which is now
entered in generation 2; the NFT's source appears under its patched-copy path
(`patch/src/src/traitforge/contracts/TraitForgeNft/TraitForgeNft.sol`).

## Reproduce

```bash
_shared/run-poc/run_poc.sh 37915-h-01-wrong-minting-logic-based-on-total-token-count-across-g_exp -vvvvv
```

The in-browser Playground synthetic (`crypto-training`) runs the same real
`TraitForgeNft` (via a subclass that only shrinks `maxTokensPerGen` 10000→3 so a second
generation is reachable in one call) and measures the concrete harm: `mintWithBudget`
mints **0** of a 20-token generation-2 batch, and all 20 are recoverable only by sending
20 separate `mintToken` transactions.

Sources: [AuditVault finding #37915](https://github.com/Auditware/AuditVault/blob/main/findings/37915-h-01-wrong-minting-logic-based-on-total-token-count-across-g.md) · [Code4rena report](https://code4rena.com/reports/2024-07-traitforge) · [vulnerable file](https://github.com/code-423n4/2024-07-traitforge/blob/main/contracts/TraitForgeNft/TraitForgeNft.sol#L215)
