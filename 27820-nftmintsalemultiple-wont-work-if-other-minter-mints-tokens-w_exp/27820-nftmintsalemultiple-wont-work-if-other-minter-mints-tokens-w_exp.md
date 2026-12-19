# Vibe — another minter can occupy an id the sale is selling

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/27820-nftmintsalemultiple-wont-work-if-other-minter-mints-tokens-w.md -->
<!-- date: 2023-06 -->

## Key info

| | |
|---|---|
| **Protocol** | Vibe |
| **Finding** | MixBytes, June 2023, AuditVault 27820 |
| **Vulnerable code** | `buyNFT` calls `nft.mintWithId(recipient, id)` |
| **Harm** | Id 7 is taken, so the 1 ETH sale collects 0. The exclusive-minter control collects 1 ETH. |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

`NFTMintSaleMultiple.buyNFT` mints one predetermined id with `mintWithId`. The ERC721 is shared. Any other minter can create that id first. The sale's call then reverts because the id exists, and that 1 ETH listing cannot complete.

## The vulnerable code

The report points at `NFTMintSaleMultiple.sol` L77.

```solidity
function buyNFT(address recipient) external payable {
    require(msg.value == price, "price");
    uint256 tokenId = id;
    // @> VULN: mintWithId reverts when another minter already took this id.
    nft.mintWithId(recipient, tokenId);
    sold += 1;
    collected += msg.value;
}
```

## Root cause

The sale does not own the id space. `mintWithId` is a global write on the NFT. The sale assumes the id is still free at purchase time. Nothing in the sale stops a second minter from using the same id.

## Preconditions

The NFT allows a minter other than this sale. The sale is offering id 7 at 1 ETH. The external minter gets there first. One transaction is enough for the occupying mint. The buy is attempted in the same transaction here and reverts.

## Attack walkthrough

1. The external minter calls `mintWithId` for id 7.
2. `ownerOf(7)` is that minter.
3. A buyer sends 1 ETH into `buyNFT`.
4. `nft.mintWithId(recipient, id)` reverts because id 7 exists.
5. The sale records the unsold amount as 1 ETH.
6. `sold` stays 0 and `collected` stays 0. The 1 ETH is refunded to the buyer.

Control: `mintWithId` is restricted to the sale. The external mint reverts. `buyNFT` collects 1 ETH and the buyer owns id 7.

## Diagrams

```mermaid
flowchart TD
    A["Sale is offering id 7 for 1 ETH"] --> B["Another minter calls mintWithId for id 7"]
    B --> C["VULN: buyNFT calls mintWithId and the id exists"]
    C --> D["The buy reverts"]
    D --> E["sold is 0 and collected is 0"]
    E --> F["Control exclusive minter collects 1 ETH"]
```

## Impact

The buyer cannot purchase id 7. The sale collects 0 of the 1 ETH price. With minting limited to the sale, that same purchase collects 1 ETH and the buyer receives the NFT.

## Remediation

Use only `mint` or only `mintWithId` on a given `VibeERC721`, which is the MixBytes recommendation. The sale should be the only account allowed to mint ids inside its range.

## Fix

**Reserve `mintWithId` for the sale that is offering the id.** `NFTMintSaleMultiple` claims `VibeERC721`'s `minter` slot in its constructor, and that slot can be claimed only once. `buyNFT` still calls `mintWithId`. Storage layout and the external functions stay the same.

```diff
     function setMinter(address minter_) external {
+        require(minter == address(0), "minter set");
+        require(minter_ != address(0), "zero minter");
         minter = minter_;
     }

         price = price_;
+        nft.setMinter(address(this));
     }

         uint256 tokenId = id;
-        // @> VULN: mintWithId reverts when another minter already took this id.
+        // This sale is the only minter, so tokenId is still free.
         nft.mintWithId(recipient, tokenId);
```

**Why it stops the exploit.** `run()` still sends 1 ETH and calls `mintWithId` for id 7. The sale already holds the minter slot, so that call reverts with `minter` before `buyNFT`. Id 7 stays unminted, `sold` stays 0, and `collected` stays 0. A later `buyNFT` of 1 ETH still mints id 7 to the buyer and the sale collects 1 ETH.

**Provenance.** MixBytes recommended that one `VibeERC721` allow only `mint` or only `mintWithId` ([Vibe audit, finding 2](https://github.com/mixbytes/audits_public/blob/master/Vibe/README.md#2-nftmintsalemultiple-wont-work-if-other-minter-mints-tokens-with-an-id-intersected-with-the-id-range-on-sale)). The client acknowledged it as expected behavior for the UI to check, and the re-audit commit `985a4265` did not change either mint function. This reduction has no sequential `mint`, and the occupying caller uses `mintWithId`, so a mode flag would not stop the call the PoC makes. The control already shows the reservation that does: the sale is the only minter. `setMinter` is permissionless here and the exploit deploys the NFT, so `onlyOwner` would leave the attacker in charge; the claim is one-shot instead. There is no caller denylist.

**Verified with Foundry.** Patched contracts: [patch/src/test/27820-nftmintsalemultiple-wont-work-if-other-minter-mints-tokens-w.sol](patch/src/test/27820-nftmintsalemultiple-wont-work-if-other-minter-mints-tokens-w.sol). Tests: [test/27820-nftmintsalemultiple-wont-work-if-other-minter-mints-tokens-w_patch.sol](test/27820-nftmintsalemultiple-wont-work-if-other-minter-mints-tokens-w_patch.sol).

```bash
cd 27820-nftmintsalemultiple-wont-work-if-other-minter-mints-tokens-w_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_intersecting_id_blocks_the_sale` (control, original code) | PASS: unsold 1 ETH, `collected` 0, the attacker owns id 7 |
| `test_control_exclusive_minter_sells_the_id` (control, original code) | PASS: `sold` 1, `collected` 1 ETH, the buyer owns id 7 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `minter`; id 7 stays unminted; a later buy collects 1 ETH and the buyer owns id 7 |
| `test_patched_exclusiveMinterStillSells` (functionality) | PASS: an intruder cannot replace the minter or mint id 7; the buyer owns id 7 and the sale collects 1 ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. **Go to the fix** marks `require(msg.sender == minter, "minter")`, the check that reverts the occupying mint.

## How to reproduce

```bash
cd 27820-nftmintsalemultiple-wont-work-if-other-minter-mints-tokens-w_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/27820-nftmintsalemultiple-wont-work-if-other-minter-mints-tokens-w.md
- MixBytes report: https://github.com/mixbytes/audits_public/blob/master/Vibe/README.md
- Audited file: `contracts/mint/NFTMintSaleMultiple.sol` at `d08057edbaf83b00d94dcaca2a05e3c44a45e4d9` L77
