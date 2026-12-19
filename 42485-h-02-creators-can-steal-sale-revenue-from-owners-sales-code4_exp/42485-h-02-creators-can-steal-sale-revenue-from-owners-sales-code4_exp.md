# Foundation — Creators can steal sale revenue from owners' sales

> **Vulnerability classes:** impact/loss-of-funds/direct-drain · genome/royalty-edge-cases · spot-price

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/42485-h-02-creators-can-steal-sale-revenue-from-owners-sales-code4_exp.sol](test/42485-h-02-creators-can-steal-sale-revenue-from-owners-sales-code4_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/42485-h-02-creators-can-steal-sale-revenue-from-owners-sales-code4.md -->
<!-- date: 2022-02 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `sector/nft` · `sector/nft-marketplace` · genome: `spot-price` · `direct-drain` · `integer-bounds` · `oracle-manipulation-resistance` · `royalty-edge-cases`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — on a secondary sale, if the seller is listed as a royalty recipient, `isCreator=true` and **ownerRev=0**; creator takes `price − fee` |
| **Protocol** | [Foundation](https://code4rena.com/reports/2022-02-foundation) — `NFTMarketCreators` / `NFTMarketFees` |
| **Vulnerable code** | `_getCreatorPaymentInfo` seller-in-recipients short-circuit; `_getFees` creator-sale branch |
| **Bug class** | Incorrect creator detection via mutable royalty registry |
| **Finding** | Code4rena — Foundation, 2022-02 · #42485 (H-02) · reporter **jmak** / IllIllI |
| **Report** | [2022-02-foundation](https://code4rena.com/reports/2022-02-foundation) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/42485-h-02-creators-can-steal-sale-revenue-from-owners-sales-code4.md) |
| **Status** | Audit finding — confirmed by Foundation; fixed by decoupling `isCreator` from royalty overrides. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Secondary sales should pay ~10% royalty to creators and the rest to the seller.
2. If `getRoyalties` lists the **seller** as a recipient, the market treats the sale as a **creator sale** (`isCreator=true`).
3. Creator-sale branch sets `creatorRev = price - fee` and leaves `ownerRev = 0`.
4. Creator updates the Royalty Registry right before settlement.
5. HARM in the PoC: **10 ETH** sale → seller gets **0**, creator receives **9.5 ETH** (after 5% secondary fee).

---

## The vulnerable code

From `code-423n4/2022-02-foundation` `NFTMarketCreators.sol` / `NFTMarketFees.sol`:

```solidity
if (_recipients[i] == seller) {
    return (_recipients, recipientBasisPoints, true); // @> VULN: isCreator
}

if (isCreator) {
    creatorRev = price - foundationFee; // @> VULN: ownerRev stays 0
} else {
    creatorRev = (price * CREATOR_ROYALTY_BASIS_POINTS) / BASIS_POINTS;
    ownerRevTo = seller;
    ownerRev = price - foundationFee - creatorRev;
}
```

**Fix (shipped):** determine `isCreator` via `tokenCreator` (or similar), not royalty-recipient membership; always compute owner revenue separately from royalties.

---

## Root cause

`isCreator` was overloaded to mean both "seller is the creator" and "seller appears in royalty recipients" (needed for split primary sales). The Royalty Registry makes recipient lists mutable post-mint, so a creator can flip a secondary sale into the creator-sale payout path on demand.

---

## Preconditions

- NFT has mutable royalty info (Royalty Registry / `IGetRoyalties`).
- Secondary sale of a token the creator does not own.
- Creator (or bribed party) can update recipients before settlement.

---

## Attack walkthrough

1. Baseline secondary split: fee 5%, royalty 10%, owner 85%.
2. Creator sets royalties to include the seller address.
3. `_getCreatorPaymentInfo` returns `isCreator=true`.
4. `_getFees` assigns all post-fee revenue to creator; ownerRev=0.
5. Buyer pays 10 ETH; creator receives 9.5 ETH; seller receives 0.

---

## Diagrams

```mermaid
flowchart TD
    A["Secondary sale of NFT"] --> B["Creator updates royalty recipients to include seller"]
    B --> C["_getCreatorPaymentInfo sees seller in recipients"]
    C --> D["isCreator = true"]
    D --> E["creatorRev = price - fee; ownerRev = 0"]
    E --> F["HARM: seller unpaid; creator steals sale revenue"]
```

```mermaid
sequenceDiagram
    participant C as Creator
    participant M as MarketFees
    participant B as Buyer
    participant S as Seller
    C->>C: setRoyalties include seller
    B->>M: buy price=10 ETH seller=S
    M->>M: isCreator true via seller-in-recipients
    M->>C: 9.5 ETH creatorRev
    M->>S: 0 ownerRev
```

## Remediation

```diff
- (creatorRecipients, creatorShares, isCreator) = _getCreatorPaymentInfo(..., seller);
+ bool isCreator = (tokenCreator(nft, tokenId) == seller);
+ (creatorRecipients, creatorShares) = _getCreatorPaymentInfo(nft, tokenId); // no seller short-circuit
```

## Fix

**Decide isCreator from tokenCreator, not royalty recipients.** `_getFees` now looks up `tokenCreator` and sets `isCreator` only when that address is the seller. `_getCreatorPaymentInfo` still returns royalty recipients, but listing the seller among them no longer flips a secondary sale onto the creator-sale payout path. Storage layout and the external `getFees` interface stay the same. This is the fix Foundation shipped ([sponsor comment on the finding](https://github.com/code-423n4/2022-02-foundation-findings/issues/30#issuecomment-1060623733)).

```diff
+    function tokenCreator(uint256 /*tokenId*/) external view returns (address payable) {
+        return payable(creator);
+    }
...
                 if (_recipients[i] != address(0)) {
                     hasRecipient = true;
-                    if (_recipients[i] == seller) {
-                        return (_recipients, _bps, true); // @> VULN: seller-as-recipient ⇒ isCreator=true (steals ownerRev)
-                    }
                 }
...
-        bool isCreator;
-        (creatorRecipients, creatorShares, isCreator) = _getCreatorPaymentInfo(nftContract, tokenId, seller);
+        bool isCreator = false;
+        // FIX: Foundation's shipped _getFees looks up tokenCreator instead of
+        // trusting the isCreator flag from royalty-recipient membership.
+        try MutableRoyaltiesNFT(nftContract).tokenCreator(tokenId) returns (address payable _creator) {
+            isCreator = _creator == seller;
+        } catch {}
+        (creatorRecipients, creatorShares,) = _getCreatorPaymentInfo(nftContract, tokenId, seller);
...
-        // Re-derive isCreator for assertions (seller-in-recipients).
-        (,, isCreatorFlag) = _getCreatorPaymentInfo(nftContract, tokenId, seller);
+        // Re-derive isCreator the same way as _getFees (tokenCreator == seller).
+        try MutableRoyaltiesNFT(nftContract).tokenCreator(tokenId) returns (address payable _creator) {
+            isCreatorFlag = _creator == seller;
+        } catch {}
```

**Why it stops the exploit.** After the royalty rewrite, `getFees` still sees the seller in the recipient list, but `isCreator` is `tokenCreator == seller`, which is false. The secondary split therefore keeps `ownerRev = 8.5 ETH` on a 10 ETH sale. The PoC then hits `require(ic1, "flagged as creator sale")` and reverts, so the 10 ETH settlement never runs and the creator does not receive 9.5 ETH.

**Provenance.** Foundation confirmed H-02 and described the shipped `_getFees` change: look up `ITokenCreator.tokenCreator`, set `isCreator = (_creator == seller)`, and stop taking `isCreator` from `_getCreatorPaymentInfo`. The auditors had recommended always calculating owner revenue separately from royalties. This reduction adds `tokenCreator` on `MutableRoyaltiesNFT` as the `ITokenCreator` stand-in. Later Foundation markets also treat a sole royalty recipient who is the seller as a creator sale; that later rule is not the 2022-02 shipped fix and is not applied here.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/42485-h-02-creators-can-steal-sale-revenue-from-owners-sales-code4.sol](patch/src/test/42485-h-02-creators-can-steal-sale-revenue-from-owners-sales-code4.sol); [test/42485-h-02-creators-can-steal-sale-revenue-from-owners-sales-code4_patch.sol](test/42485-h-02-creators-can-steal-sale-revenue-from-owners-sales-code4_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_creator_steals_secondary_sale_revenue` (control, original code) | PASS: seller 0, creator 9.5 ETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `flagged as creator sale`; seller, creator, and market balances stay 0 |
| `test_patched_secondarySalePaysSellerAfterRoyaltyRewrite` (secondary sale still works) | PASS: after the seller is listed as a recipient, seller 8.5 ETH, creator 1 ETH, treasury 0.5 ETH |
| `test_patched_creatorPrimarySaleStillPaysCreator` (creator sale still works) | PASS: creator receives 8.5 ETH, treasury 1.5 ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed fee split. "Go to the fix" stops on `isCreator = _creator == seller` in the post-rug `getFees` call.

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/42485-h-02-creators-can-steal-sale-revenue-from-owners-sales-code4_exp
forge test -vvv
# Fully local -- payable run() supplies the 10 ETH sale.
```

## Sources

- AuditVault finding: [42485-h-02-creators-can-steal-sale-revenue-from-owners-sales-code4.md](https://github.com/Auditware/AuditVault/blob/main/findings/42485-h-02-creators-can-steal-sale-revenue-from-owners-sales-code4.md)
- Code4rena report: [2022-02-foundation](https://code4rena.com/reports/2022-02-foundation)
- Vulnerable repo: [code-423n4/2022-02-foundation@a03a7e1](https://github.com/code-423n4/2022-02-foundation/blob/a03a7e198c1dfffb1021c0e8ec91ba4194b8aa12/contracts/mixins/NFTMarketCreators.sol)
