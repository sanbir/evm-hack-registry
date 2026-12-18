# Origin: a malicious ERC20 currency bricks an accepted offer

> **Vulnerability classes:** `vuln/dos/frozen-funds` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/17097-remote-code-execution-through-arbitrary-erc20-implementation.md -->
<!-- date: 2018-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The seller cannot finalize. Offer status stays accepted and the seller receives 0 |
| **Vulnerable contract** | `Marketplace.paySeller` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2018-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Untrusted ERC20 used as the offer currency |

## TL;DR

`makeOffer` stores any address as the offer currency. `paySeller` then requires that currency's `transfer` to succeed. A token that reverts on `transfer` makes `finalize` revert, so an accepted offer can never be completed. The seller's balance stays 0.

## Background

Trail of Bits' November 2018 Origin Protocol review. The report calls the issue remote code execution through an arbitrary ERC20. The concrete effect in `paySeller` is a grief: Bob offers a token that reverts on every `transfer`, Alice accepts, and finalization can never succeed. The short-term fix is a revoke path that does not call the currency. The long-term fix is a currency whitelist.

## The vulnerable code

```solidity
require(IERC20(offer.currency).transfer(offer.buyer, offer.refund), "Refund failed"); // @> VULN
require(IERC20(offer.currency).transfer(listing.seller, value), "Transfer failed");
```

The first `transfer` reverts, so the seller payout on the next line never runs and the offer status is never set to finalized.

```diff
- require(offer.currency.transfer(offer.buyer, offer.refund), "Refund failed");
- require(offer.currency.transfer(listing.seller, value), "Transfer failed");
+ // revoke the accepted offer without calling currency, or only allow a whitelisted currency
```

## Root cause

The currency is caller-chosen and the finalization path treats its return value as a hard requirement. There is no way for the seller or arbitrator to clear an accepted offer without that call.

## Preconditions

- A listing exists.
- The buyer passes a contract whose `transferFrom` returns true and whose `transfer` reverts.
- The seller accepts the offer.

## Attack walkthrough

1. Bob calls `makeOffer` with the malicious token for 1000 units. `transferFrom` returns true, so the offer is stored.
2. Alice accepts. Status becomes accepted.
3. `finalize` calls `paySeller`. The refund `transfer` reverts.
4. Status is still accepted. The seller's balance of the token is 0.

## Diagrams

```mermaid
flowchart TD
    A["Buyer passes a custom ERC20 as the offer currency"] --> B["makeOffer stores that address on the offer"]
    B --> C["Seller accepts the offer"]
    C --> D["VULN: paySeller requires currency.transfer"]
    D --> E["The token reverts"]
    E --> F["Offer stays accepted and the seller receives 0"]
    B --> G["Control uses an honest token"]
    G --> H["Control finalize sets status finalized and pays the seller"]
```

## Impact

Alice cannot complete the sale and cannot revoke it without another call into the same token. The accepted offer is stuck. An honest currency in the control finalizes and pays the seller 1000 units.

## Remediation

Let the seller or the arbitrator revoke an accepted offer without calling the currency, and restrict `makeOffer` to a whitelist of token addresses.

## Fix

**Book offer payouts for withdrawal instead of transferring the currency at finalization.**
`paySeller` credits the buyer refund and the seller payout to `owed[currency][payee]` only while
`offer.status != 3`, and a new `withdraw(currency)` pays them out. `finalize` no longer calls the
offer currency at all, then sets the status to 3, so a second call reverts with `already finalized`
and does not credit again. The existing state variables keep their slots (`owed` is appended after
`offers`), and `paySeller` becomes `internal`, as it is `private` in Origin's contract.

```diff
-    function paySeller(uint256 listingID, uint256 offerID) public {
+    function paySeller(uint256 listingID, uint256 offerID) internal {
         Listing storage listing = listings[listingID];
         Offer storage offer = offers[listingID][offerID];
         uint256 value = offer.value - offer.refund;
-        if (offer.currency == address(0)) {
-            require(payable(offer.buyer).send(offer.refund), "ETH refund failed");
-            require(payable(listing.seller).send(value), "ETH send failed");
+        // FIX: book the payouts instead of sending them; closing the offer no longer calls the currency
+        require(offer.status != 3, "already finalized");
+        owed[offer.currency][offer.buyer] += offer.refund;
+        owed[offer.currency][listing.seller] += value;
+    }
+
+    // FIX: payouts are pulled per currency. A token that reverts only blocks withdrawals of itself.
+    mapping(address => mapping(address => uint256)) public owed; // currency => payee => amount
+
+    function withdraw(address currency) external {
+        uint256 amount = owed[currency][msg.sender];
+        owed[currency][msg.sender] = 0;
+        if (currency == address(0)) {
+            (bool ok, ) = payable(msg.sender).call{value: amount}("");
+            require(ok, "ETH send failed");
         } else {
-            require(IERC20(offer.currency).transfer(offer.buyer, offer.refund), "Refund failed"); // @> VULN: finalization requires the untrusted currency transfer to succeed
-            // FIX: let the seller or arbitrator revoke an accepted offer without calling currency, and whitelist currencies
-            require(IERC20(offer.currency).transfer(listing.seller, value), "Transfer failed");
+            require(IERC20(currency).transfer(msg.sender, amount), "Transfer failed");
         }
     }
```

**Why it stops the exploit.** The grief works because closing the accepted offer requires the
buyer-chosen token's `transfer` to succeed. With the fix, `finalize` only books 1000 tokens to the
seller and 0 to the buyer and sets the status to 3, so the reverting `transfer` never runs. The
same `Exploit.run()` now finds `finalized == true` and status 3 instead of 2, and its own
`require(!finalized && stuck)` reverts with `offer finalized`. The malicious token can still make
`withdraw` of that token revert, but that only affects the worthless token, not the offer. A second
`finalize` on an already closed offer reverts with `already finalized` before `owed` changes, so an
honest seller still withdraws exactly 1000 tokens, or 5 ETH, and the escrow ends at 0.

**Provenance.** Trail of Bits (TOB-Origin-003) recommended, short term, a way for the seller or
arbitrator to close an accepted offer without calling the `_currency` contract, and long term a
whitelist of currencies. Origin risk-accepted the finding: the report's fix log (Appendix D) says
the token whitelist was to be enforced in the client layer, so no contract fix exists. The patch
applies the short-term recommendation to the existing close path, using the pull-payment design
the report's code-quality appendix also suggests. A whitelist is not used because in this model
the `Exploit` deploys the `Marketplace`, so an owner-managed whitelist would be in the attacker's
hands. The ETH branch is booked the same way, since a buyer contract that rejects ETH would block
it in the same way.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/17097-remote-code-execution-through-arbitrary-erc20-implementation.sol](patch/src/test/17097-remote-code-execution-through-arbitrary-erc20-implementation.sol);
[test/17097-remote-code-execution-through-arbitrary-erc20-implementation_patch.sol](test/17097-remote-code-execution-through-arbitrary-erc20-implementation_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_malicious_currency_bricks_finalize` (control, original code) | PASS: finalize fails, status stays 2, seller holds 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `offer finalized`; the same steps leave the offer at status 3 with 1000 tokens booked to the seller |
| `test_patched_honestTokenOfferFinalizesAndPays` (ERC20 flow) | PASS: first finalize sets status 3 and books 1000; the second call reverts with `already finalized`; the seller withdraws exactly 1000 and escrow is 0; a second withdraw pays nothing |
| `test_patched_ethOfferFinalizesAndPays` (ETH flow) | PASS: first finalize sets status 3 and books 5 ETH; the second call reverts with `already finalized`; the seller withdraws exactly 5 ETH and escrow is 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `Marketplace`. "Go to the fix" stops on the line that books the
seller's payout instead of calling the malicious token.

## How to reproduce

```bash
cd 17097-remote-code-execution-through-arbitrary-erc20-implementation_exp
forge test -vv
```

`test_exploit_malicious_currency_bricks_finalize` asserts finalize fails, status stays 2, and the seller balance is 0. `test_control_honest_token_finalizes` asserts an honest token reaches status 3 and pays the seller. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/17097-remote-code-execution-through-arbitrary-erc20-implementation.md
- Trail of Bits report: https://github.com/trailofbits/publications/blob/master/reviews/origin.pdf
- Blamed functions: marketplace `makeOffer` and `paySeller` in the Origin contracts reviewed November 2018
