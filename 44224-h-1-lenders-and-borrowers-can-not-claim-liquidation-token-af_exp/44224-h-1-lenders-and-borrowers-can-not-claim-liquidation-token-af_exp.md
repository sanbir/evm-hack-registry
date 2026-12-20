# Debita: burning the veNFT receipt locks 100 AERO that lenders are supposed to claim

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44224-h-1-lenders-and-borrowers-can-not-claim-liquidation-token-af.md -->
<!-- date: 2024-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 AERO of auction proceeds stay in the loan. The lender's balance stays 0 |
| **Vulnerable contract** | `Receipt.getDataByReceipt` |
| **Attacker EOA** | `0x0000000000000000000000000000000000442241` (the auction buyer) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-10 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `ownerOf` on a burned receipt reverts the liquidation claim |

## TL;DR

`claimCollateralAsLender` reads the liquidation token's decimals through `getDataByReceipt`. That view calls `ownerOf`. After the auction buyer withdraws the veNFT, `burnReceipt` destroys the receipt and `ownerOf` reverts with `ERC721NonexistentToken`. The 100 AERO the buyer paid never reaches the lender. Reading decimals from the token, without `ownerOf`, pays the lender in full.

## Background

Sherlock's Debita Finance V3 contest, issue 156 (H-1), reported by 0xc0ffEE. The judging write-up is in `2024-10-debita-judging`. The auction buyer becomes the receipt holder, then `veNFTVault.withdraw` burns the receipt before lenders or the borrower claim.

## The vulnerable code

```solidity
uint256 _decimals = token.decimals();
address manager = vaultContract.managerAddress();
// @> VULN: ownerOf reverts after burnReceipt, and claim only needed the decimals
address currentOwnerOfReceipt = ownerOf(receiptID);
```

`ownerOf` reverts when the stored owner is the zero address. `burnReceipt` writes that zero.

## Root cause

The claim path needs `decimals` and does not need the current receipt owner. `getDataByReceipt` still calls `ownerOf`, so a burned receipt makes every later claim revert. The liquidation balance is left in the loan.

## Preconditions

- The buyer holds receipt id 1 and the vault still has the NFT attached.
- The buyer pays 100 AERO into the loan as the auction proceeds.
- The buyer then calls `withdraw`, which burns the receipt.

## Attack walkthrough

1. `buyAuction` pulls 100 AERO into the loan and records it as the claimable liquidation.
2. `withdraw` checks the buyer still owns the receipt, clears `attached_NFTID`, and calls `burnReceipt`.
3. `claimCollateralAsLender` enters `getDataByReceipt` and reverts on `ownerOf`.
4. The caught revert leaves the 100 AERO in the loan. The lender's balance is 0.
5. The control reads `decimals` from the token and transfers the 100 AERO to the lender.

## Diagrams

```mermaid
flowchart TD
    A["Buyer pays 100 AERO into the loan"] --> B["Buyer withdraws the veNFT"]
    B --> C["burnReceipt clears the receipt owner"]
    C --> D["VULN: getDataByReceipt calls ownerOf and reverts"]
    D --> E["claimCollateralAsLender never transfers"]
    E --> F["100 AERO stays in the loan and the lender receives 0"]
```

## Fix

**Catch `ownerOf` in `getDataByReceipt` after the receipt is burned.** `getDataByReceipt` now wraps `this.ownerOf` in try/catch, the same shape as the live Debita receipt. A burned receipt leaves `currentOwnerOfReceipt` at 0, so the view still returns `decimals` and `claimCollateralAsLender` can pay the 100 AERO. Storage layout and the external interface are unchanged. This is the fix Debita shipped ([Sherlock issue 156](https://github.com/sherlock-audit/2024-10-debita-judging/issues/156); verified Base receipt [`0x1e56252A5c346FBDe538d4337A04DfeEaae6A3C4`](https://basescan.org/address/0x1e56252A5c346FBDe538d4337A04DfeEaae6A3C4#code)).

```diff
         uint256 _decimals = token.decimals();
         address manager = vaultContract.managerAddress();
-        // @> VULN: ownerOf reverts after burnReceipt, and claim only needed the decimals
-        address currentOwnerOfReceipt = ownerOf(receiptID);
+        // FIX: catch ownerOf on a burned receipt so the claim can still read decimals
+        address currentOwnerOfReceipt;
+        try this.ownerOf(receiptID) returns (address owner) {
+            currentOwnerOfReceipt = owner;
+        } catch {}
```

**Why it stops the exploit.** After `withdraw`, `burnReceipt` writes owner 0. The vulnerable `ownerOf` then reverts with `ERC721NonexistentToken`, the claim never transfers, and 100 AERO stays in the loan. With the fix, the catch swallows that revert, `getDataByReceipt` returns `decimals` 18, the lender is paid 100 AERO, and the loan balance goes to 0. The exploit's `require(claimReverted, "claim")` then reverts, so `run()` rolls back.

**Provenance.** The finding recommends handling the missing-token case in `getDataByReceipt`, or reading `decimals` in the claim functions. Sherlock recorded the protocol fix as commit `8eb4deaff92b143dfb838f0eda8c5adeca2fac8c` in `DebitaFinance/Debita-V3-Contracts`; that repository is no longer public. The verified Base receipt at `0x1e56252A5c346FBDe538d4337A04DfeEaae6A3C4` implements `getDataByReceipt` as `try veNFT(address(this)).ownerOf(receiptID) returns (address owner) { currentOwnerOfReceipt = owner; } catch {}`. On that deployment `ownerOf(2)` reverts with `ERC721NonexistentToken(2)`, and `getDataByReceipt(2)` returns `decimals` 18 and `OwnerIsManager` false. The unverified Optimism receipt at `0x86a7f66a2b466423cfeacdcdc88ba5e2724ce7d2` shows the same pair of results. The patch applies that try/catch to this PoC, using `this.ownerOf` because the PoC receipt is the ERC721. The PoC's `LoanFixed` control reads `decimals` from the token; that is the second recommendation and is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/44224-h-1-lenders-and-borrowers-can-not-claim-liquidation-token-af.sol](patch/src/test/44224-h-1-lenders-and-borrowers-can-not-claim-liquidation-token-af.sol); [test/44224-h-1-lenders-and-borrowers-can-not-claim-liquidation-token-af_patch.sol](test/44224-h-1-lenders-and-borrowers-can-not-claim-liquidation-token-af_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_locks_liquidation_proceeds` (control, original code) | PASS: claim reverts, 100 AERO stays in the loan, lender balance 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `claim`; replayed claim pays the lender 100 AERO |
| `test_patched_claimAndReceiptViewsStillWork` (functionality) | PASS: live receipt views work, claim before withdraw pays 100 AERO, `getDataByReceipt` still answers after burn |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed receipt. "Go to the fix" stops on the try/catch that swallows `ownerOf` after the burn.
