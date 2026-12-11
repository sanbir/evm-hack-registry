# TraitForge — Buyer burn/nuke slashes original minter's airdrop allocation

> **Vulnerability classes:** griefing, reward-accounting, reentrancy-guard

> **Reproduction:** self-contained Foundry PoC (only `forge-std`) — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC: [test/37916-h-02-griefing-attack-on-sellers-airdrop-benefits-code4rena-t_exp.sol](test/37916-h-02-griefing-attack-on-sellers-airdrop-benefits-code4rena-t_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37916-h-02-griefing-attack-on-sellers-airdrop-benefits-code4rena-t.md -->
<!-- date: 2024-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Seller airdrop allocation slashed to zero by buyer burn after transfer |
| **Protocol** | TraitForge |
| **Vulnerable code** | `TraitForgeNft` (see `@>` in synthetic) |
| **Finding** | Code4rena · #37916 |
| **Report** | [https://code4rena.com/reports/2024-07-traitforge](https://code4rena.com/reports/2024-07-traitforge) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/37916-h-02-griefing-attack-on-sellers-airdrop-benefits-code4rena-t.md) |
| **Status** | Audit finding — reproduced as a standalone local PoC |
| **Compiler** | `^0.8.24` |

---

## TL;DR

Buyer burn/nuke slashes original minter's airdrop allocation. Harm demonstrated: **Seller airdrop allocation slashed to zero by buyer burn after transfer**.

---

## The vulnerable code

See `test/37916-h-02-griefing-attack-on-sellers-airdrop-benefits-code4rena-t.sol` — the blamed line is marked `// @> VULN`.

---

## Root cause

See the synthetic header comment and the AuditVault finding for the full root-cause write-up. The Playground preserves the vulnerable line verbatim and asserts the concrete harm in `Exploit.run()`.

## Attack walkthrough

1. Deploy the reduced vulnerable system (CREATE order: Airdrop, TraitForgeNft, SellerActor, BuyerActor).
2. Seed the preconditions from the finding (approvals, balances, whitelist).
3. Execute the attack path; the `@>` line runs.
4. `require(...)` asserts the harm.

## Diagrams

```mermaid
flowchart TD
    A["Attacker / user drives entrypoint"] --> B["Vulnerable contract path"]
    B --> C["@> VULN line executes"]
    C --> D["Harm: Seller airdrop allocation slashed to zero by buyer burn afte"]
```

## Impact

Seller airdrop allocation slashed to zero by buyer burn after transfer

## Taxonomy

- griefing, reward-accounting, reentrancy-guard

## Fix

**Only let the initial owner's own burn reduce its airdrop amount.** `burn()` calls
`subUserAmount(initialOwners[tokenId], entropy)` only when `msg.sender == initialOwners[tokenId]`.
That is the only change: the storage layout, the interface, minting, transfers and the burn
itself are as before. This is the check TraitForge shipped in its post-audit repository
([`TraitForgeNft.burn()` in TraitForge/traitforge-contracts](https://github.com/TraitForge/traitforge-contracts/blob/60920bfcb55a5915785588cd016c464bbc1f33d2/contracts/TraitForgeNft.sol#L117-L127)).

```diff
         if (!airdropContract.airdropStarted()) {
             uint256 entropy = tokenEntropy[tokenId]; // getTokenEntropy
-            // FIX: skip subUserAmount when msg.sender != initialOwners[tokenId] (or when caller is NukeFund)
-            airdropContract.subUserAmount(initialOwners[tokenId], entropy); // @> VULN: subtracts from ORIGINAL minter after transfer
+            // FIX (TraitForge's shipped fix): only the original minter's own burn reduces its airdrop amount
+            if (msg.sender == initialOwners[tokenId]) airdropContract.subUserAmount(initialOwners[tokenId], entropy);
         }
```

**Why it stops the exploit.** The attack is a burn by someone other than the minter: the seller
mints a token with 1000 entropy (1000 credited to its airdrop amount), transfers it to the buyer,
and the buyer burns it. With the fix the caller (the buyer) is not `initialOwners[tokenId]` (the
seller), so the subtraction is skipped: the token is burned, but the seller keeps its 1000 and the
airdrop total stays 1000. The run's own check that the seller was slashed to 0 reverts with
`harm: seller airdrop not slashed`, and the whole run is rolled back. A minter that burns its own
token still gives up that token's entropy, as the docs intend.

**Provenance.** The warden recommended skipping the subtraction when the caller is the NukeFund
or is not the initial owner; TraitForge confirmed the issue. Its repository
TraitForge/traitforge-contracts has `if (msg.sender == initialOwners[tokenId])` around the
subtraction from its first commit (790fa26, 2024-08-28) through current `main`. The patch applies
that guard verbatim, written as a one-line `if` so the file's line numbers stay the same. In the
real contract `nuke()` burns through the NukeFund, so `msg.sender` there is the NukeFund, never an
initial owner; the same check therefore also covers the warden's NukeFund case (a minter that
nukes its own token keeps its airdrop amount under TraitForge's fix). The PoC has no NukeFund, so
only the direct burn is exercised here.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37916-h-02-griefing-attack-on-sellers-airdrop-benefits-code4rena-t.sol](patch/src/test/37916-h-02-griefing-attack-on-sellers-airdrop-benefits-code4rena-t.sol);
[test/37916-h-02-griefing-attack-on-sellers-airdrop-benefits-code4rena-t_patch.sol](test/37916-h-02-griefing-attack-on-sellers-airdrop-benefits-code4rena-t_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_buyer_burn_slashes_seller_airdrop` (control, original code) | PASS: the buyer's burn takes the seller's airdrop amount from 1000 to 0, total 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `harm: seller airdrop not slashed`; replayed, the buyer's burn leaves the seller at 1000, total 1000 |
| `test_patched_minterSelfBurnStillRemovesOwnAirdrop` (functionality) | PASS: minter with 500 + 300 burns the 500 token, its amount drops to 300 |
| `test_patched_buyerCanStillBurn` (functionality) | PASS: the buyer can still burn a transferred token; the seller keeps its 700 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `TraitForgeNft`. "Go to the fix" stops on the guarded subtraction
in `burn()`, which the buyer's call now skips.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/37916-h-02-griefing-attack-on-sellers-airdrop-benefits-code4rena-t.md)
- [Code4rena report](https://code4rena.com/reports/2024-07-traitforge)
- Reduced from: `code-423n4/2024-07-traitforge contracts/TraitForgeNft/TraitForgeNft.sol burn()`
