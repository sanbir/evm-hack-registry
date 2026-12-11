# TraitForge: onlyOwner on initializeAlphaIndices bricks mint, budget mint, and forge

> **Vulnerability classes:** `vuln/access-control/broken-logic`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37920-h-06-minttoken-mintwithbudget-and-forge-in-the-traitforgenft.md -->
<!-- date: 2024-07 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | mintToken, mintWithBudget, and forge all revert. No NFT is issued once a generation fills |
| **Vulnerable contract** | `EntropyGenerator.initializeAlphaIndices` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Local synthetic · 2024-07 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | The NFT contract calls a function gated by onlyOwner |

## TL;DR

`initializeAlphaIndices` is `whenNotPaused onlyOwner`. `TraitForgeNft._incrementGeneration` is what calls it, after `generationMintCounts` reaches `maxTokensPerGen`. The NFT contract is `allowedCaller`, not the owner. With the cap set to 1, the first `mintToken`, `mintWithBudget`, and `forge` each hit the cap, call the entropy contract, and revert on `onlyOwner`. No generation advances and `initialized` stays false. Replacing the modifier with `onlyAllowedCaller` lets the same mint open generation 2.

## The vulnerable code

```solidity
modifier onlyOwner() {
    require(msg.sender == owner, "onlyOwner"); // @> VULN
    _;
}

function initializeAlphaIndices() public whenNotPaused onlyOwner {
    initialized = true;
}
```

```solidity
entropyGenerator.initializeAlphaIndices();
```

The recommended change is `onlyAllowedCaller`. The control sets that path and `tryMint` returns true, `fixedInitialized` is true, and `currentGeneration` is 2.

## Root cause

The function was given the owner's modifier instead of the modifier that names the NFT contract. Every mint path that rolls a generation depends on that call succeeding.

## Preconditions

- `allowedCaller` is the NFT contract. `owner` is a different address.
- `maxTokensPerGen` is reached by the mint being attempted. The audited code uses a large cap; this run sets it to 1 so the roll happens on the first mint. The revert is the same one the report describes.

## Attack walkthrough

1. `tryMint` calls `mintToken`. The generation count becomes 1, which is the cap, so `_incrementGeneration` runs.
2. The NFT calls `initializeAlphaIndices`. `whenNotPaused` passes. `onlyOwner` sees the NFT as `msg.sender` and reverts.
3. The mint rolls back. `tryMintWithBudget` and `tryForge` do the same thing.
4. `failedMints` is 3. Generation is still 1. No index was initialized.

## Diagrams

```mermaid
flowchart TD
    A["mintToken or forge reaches maxTokensPerGen"] --> B["_incrementGeneration calls initializeAlphaIndices"]
    B --> C["onlyOwner rejects the NFT contract"]
    C --> D["The mint reverts and the generation does not advance"]
    D --> E["mintWithBudget and forge fail the same way"]
```

## Impact

Users cannot mint, mint against a budget, or forge once a generation is full. With a cap of 1 that is immediate: all three entry points revert and the collection cannot issue the next token. This is a liveness break of the core issuance functions, not a token profit, so the Playground profit is 0.

## Fix

**Let the NFT contract (allowedCaller) call initializeAlphaIndices.** `initializeAlphaIndices` is
guarded by `onlyAllowedCaller` instead of `onlyOwner`. That is the only code change: `onlyOwner`
still guards `setAllowedCaller`, and the storage layout and interface are as before (the other
changed line only rewrites the `// @> VULN` comment on `onlyOwner`).

```diff
-    function initializeAlphaIndices() public whenNotPaused onlyOwner {
+    function initializeAlphaIndices() public whenNotPaused onlyAllowedCaller { // FIX: the NFT contract (allowedCaller) may call it
         initialized = true;
     }
```

**Why it stops the exploit.** The harm is that the call from `TraitForgeNft._incrementGeneration`
reverts, so every mint that fills a generation fails. With the fix, `msg.sender` (the NFT contract)
is the `allowedCaller`, the check passes and `initialized` is set. In the same run the first
`mintToken` succeeds and opens generation 2, so the run's check that it failed
(`require(!mintOk, ...)`) reverts with `mintToken should revert` and the run is rolled back. Called
again on the patched contracts, `mintToken`, `mintWithBudget` and `forge` all succeed: 0 failed
mints and the generation goes from 1 to 4 (the cap is 1 token per generation).

**Provenance.** The Code4rena 2024-07 TraitForge report, H-06
([issue #213](https://github.com/code-423n4/2024-07-traitforge-findings/issues/213), sponsor
confirmed), recommends replacing `onlyOwner` with `onlyAllowedCaller` on `initializeAlphaIndices`.
The issue links no fix PR, so this patch is that recommendation, applied as written.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37920-h-06-minttoken-mintwithbudget-and-forge-in-the-traitforgenft.sol](patch/src/test/37920-h-06-minttoken-mintwithbudget-and-forge-in-the-traitforgenft.sol);
[test/37920-h-06-minttoken-mintwithbudget-and-forge-in-the-traitforgenft_patch.sol](test/37920-h-06-minttoken-mintwithbudget-and-forge-in-the-traitforgenft_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_mint_budget_and_forge_revert` (control, original code) | PASS: 3 failed mints, generation stays 1, indices not initialized |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `mintToken should revert`; afterwards `mintToken`, `mintWithBudget` and `forge` succeed, 0 failed mints, generation 4, `initialized` true |
| `test_patched_onlyAllowedCallerMayInitialize` (functionality) | PASS: the owner and an outsider get `onlyAllowedCaller`, the NFT contract may initialize; `setAllowedCaller` is still `onlyOwner` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed contracts. "Go to the fix" stops on the `onlyAllowedCaller` check that
now lets the NFT contract through.

## How to reproduce

```bash
cd 37920-h-06-minttoken-mintwithbudget-and-forge-in-the-traitforgenft_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/37920-h-06-minttoken-mintwithbudget-and-forge-in-the-traitforgenft.md
- Report: https://code4rena.com/reports/2024-07-traitforge
- Blamed line: https://github.com/code-423n4/2024-07-traitforge/blob/279b2887e3d38bc219a05d332cbcb0655b2dc644/contracts/EntropyGenerator/EntropyGenerator.sol#L206
- Call site: https://github.com/code-423n4/2024-07-traitforge/blob/279b2887e3d38bc219a05d332cbcb0655b2dc644/contracts/TraitForgeNft/TraitForgeNft.sol#L353
