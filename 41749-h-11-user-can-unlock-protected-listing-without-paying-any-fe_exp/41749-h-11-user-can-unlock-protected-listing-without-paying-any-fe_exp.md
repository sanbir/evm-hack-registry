# Flayer: a protected listing is unlocked for the raw principal and the compounded fee is never paid

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/defi/fee-manipulation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41749-h-11-user-can-unlock-protected-listing-without-paying-any-fe.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 2055890410801920 of collection-token interest is not burned. The NFT is returned after a payment of 0.4 ether |
| **Vulnerable contract** | `ProtectedListings.adjustPosition` |
| **Attacker EOA** | `0x0000000000000000000000000000000000417491` (the listing owner) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Nominal repayment zeroes `tokenTaken` and skips the compounded unlock fee |

## TL;DR

`adjustPosition` subtracts the caller's nominal repayment from `tokenTaken` and never divides by the compounded checkpoint factor. A listing that took 0.4 ether has an unlock price of 402055890410801920 after the stored factor is applied. Paying 0.4 ether sets `tokenTaken` to 0, so `unlockProtectedListing` burns a fee of 0 and returns the NFT. The unpaid interest is 2055890410801920. Dividing the repayment by the factor leaves a nonzero price.

## Background

Sherlock's August 2024 Flayer contest, issue 269 (H-11). `unlockPrice` compounds `tokenTaken` from the listing checkpoint to the current checkpoint. `adjustPosition` updates `tokenTaken` as if that compound factor were 1. The report's PoC warps seven days and shows the price falling from 402055890410801920 to 0.

## The vulnerable code

```solidity
collectionToken.transferFrom(msg.sender, address(this), absAmount * 10 ** collectionToken.denomination());
paid = absAmount * 10 ** collectionToken.denomination();
// @> VULN: tokenTaken is reduced by the nominal amount, not amount/compoundedFactor
_protectedListings[_collection][_tokenId].tokenTaken -= uint96(absAmount);
```

The checkpoints used here are the ones that reproduce the report's price: factor 1e18 at the start and 1005139726027004800 afterwards. `compound` returns `principle * factor / 1e18`.

## Root cause

Health and unlock price both read the compounded `tokenTaken`. The debt adjustment writes the uncompounded amount. Once `tokenTaken` is 0, every later read of the price is 0, including the burn in `unlockProtectedListing`.

## Preconditions

- A protected listing has `tokenTaken` of 0.4 ether and the report's compounded factor.
- `MAX_PROTECTED_TOKEN_AMOUNT` is 0.95 ether, so repaying 0.4 ether through `adjustPosition` is not rejected as a full repay.
- The listings contract holds the 0.6 ether of collection tokens that were not taken, and the owner holds the 0.4 ether that was taken.

## Attack walkthrough

1. `unlockPrice` returns 402055890410801920.
2. The owner approves and calls `adjustPosition` with -0.4 ether. The contract pulls exactly 0.4 ether.
3. `tokenTaken` becomes 0. The next `unlockPrice` is 0.
4. `unlockProtectedListing` burns a fee of 0 and sends the NFT back to the owner.
5. The control divides 0.4 ether by the factor before subtracting. `tokenTaken` and `unlockPrice` both stay above 0, and the NFT is not released.

## Diagrams

```mermaid
flowchart TD
    A["Listing tokenTaken is 0.4 ether"] --> B["Compounded unlock price is 402055890410801920"]
    B --> C["Owner repays the raw 0.4 ether"]
    C --> D["VULN: tokenTaken is reduced by the nominal amount"]
    D --> E["Unlock price falls to 0"]
    E --> F["NFT is returned and 2055890410801920 of interest is not burned"]
```

## Fix

**Scale adjustPosition by the compounded factor before writing tokenTaken.** `tokenTaken` is the uncompounded principal. `adjustPosition` now divides the nominal collection-token amount by the same factor ratio `compound()` uses, then adds or subtracts that principal. Storage layout and the external interface stay as they are.

```diff
         uint256 absAmount = uint256(_amount < 0 ? -_amount : _amount);
+        // FIX: tokenTaken is principal. Divide the nominal amount by the same factor compound() applies.
+        Checkpoint memory initialCheckpoint = checkpoints[_collection][protectedListing.checkpoint];
+        Checkpoint memory currentCheckpoint = _currentCheckpoint(_collection);
+        uint256 compoundedFactor = initialCheckpoint.timestamp >= currentCheckpoint.timestamp
+            ? 1e18
+            : currentCheckpoint.compoundedFactor * 1e18 / initialCheckpoint.compoundedFactor;
+        uint96 principalDelta = uint96(absAmount * 1e18 / compoundedFactor);
         CollectionToken collectionToken = locker.collectionToken(_collection);
         if (_amount < 0) {
             if (debt + int256(absAmount) >= int256(MAX_PROTECTED_TOKEN_AMOUNT)) revert("IncorrectFunctionUse");
             collectionToken.transferFrom(msg.sender, address(this), absAmount * 10 ** collectionToken.denomination());
             paid = absAmount * 10 ** collectionToken.denomination();
-            // @> VULN: tokenTaken is reduced by the nominal amount, not amount/compoundedFactor
-            _protectedListings[_collection][_tokenId].tokenTaken -= uint96(absAmount);
+            _protectedListings[_collection][_tokenId].tokenTaken -= principalDelta;
         } else {
             if (_amount > debt) revert("InsufficientCollateral");
             collectionToken.transfer(msg.sender, absAmount * 10 ** collectionToken.denomination());
-            _protectedListings[_collection][_tokenId].tokenTaken += uint96(absAmount);
+            _protectedListings[_collection][_tokenId].tokenTaken += principalDelta;
         }
```

**Why it stops the exploit.** The owner still calls `adjustPosition` with -0.4 ether, and the contract still pulls 0.4 ether. The stored factor is 1005139726027004800, so the principal reduction is 397954622270350216 and `tokenTaken` falls to 2045377729649784. `unlockPrice` stays 2055890410801920. `unlockProtectedListing` then burns that interest from the owner. The owner has already transferred their 0.4 ether and holds nothing else, so `burnFrom` panics with an arithmetic underflow and `run()` reverts. The NFT stays in the locker, `tokenTaken` stays 0.4 ether, the 0.4 ether payment is rolled back, and `feeBurned` stays 0.

**Provenance.** Sherlock 2024-08 Flayer issue 269 (H-11) recommends dividing `absAmount` by the compounded factor before updating `tokenTaken`. The issue is sponsor-confirmed and marked Will Fix. The contest snapshot still writes the nominal amount, and no public fix commit was found, so this patch is that recommendation. The ratio is the one `compound()` already uses (`currentFactor * 1e18 / initialFactor`, or 1e18 when the checkpoint timestamp has not moved). The repay branch and the borrow branch are both scaled. On a 0.1 ether borrow the integer division leaves the new unlock price 1 wei under the nominal increase, at 502055890410801919. `ProtectedListingsFixed` is unchanged.

**Verified with Foundry.** The patched copy is
[patch/src/test/41749-h-11-user-can-unlock-protected-listing-without-paying-any-fe.sol](patch/src/test/41749-h-11-user-can-unlock-protected-listing-without-paying-any-fe.sol)
and the tests are
[test/41749-h-11-user-can-unlock-protected-listing-without-paying-any-fe_patch.sol](test/41749-h-11-user-can-unlock-protected-listing-without-paying-any-fe_patch.sol).

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/41749-h-11-user-can-unlock-protected-listing-without-paying-any-fe_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unlocks_without_the_compounded_fee` (control, original code) | PASS: fair price 402055890410801920, price after the 0.4 ether repay is 0, fee burned 0, NFT returned to the exploit |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with an arithmetic panic; NFT stays in the locker, `tokenTaken` stays 0.4 ether, unlock price stays 402055890410801920, owner keeps 0.4 ether, listings keep 0.6 ether |
| `test_patched_repayLeavesInterestAndUnlockPaysIt` (honest repay, then unlock) | PASS: after 0.4 ether, `tokenTaken` is 2045377729649784 and `unlockPrice` is 2055890410801920; paying that interest burns it and returns the NFT |
| `test_patched_borrowIncreaseTracksNominal` (honest borrow) | PASS: borrowing 0.1 ether adds 99488655567587554 of principal and sets `unlockPrice` to 502055890410801919 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed listings. "Go to the fix" stops on the division that turns 0.4 ether into 397954622270350216 of principal.
