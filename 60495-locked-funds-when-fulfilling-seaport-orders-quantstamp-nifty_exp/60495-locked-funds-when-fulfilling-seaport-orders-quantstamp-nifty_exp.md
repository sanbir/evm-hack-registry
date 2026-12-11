# NiftyApes — a second Seaport offer item locks 500 SIDE

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/input-validation/missing

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/60495-locked-funds-when-fulfilling-seaport-orders-quantstamp-nifty_exp.sol](test/60495-locked-funds-when-fulfilling-seaport-orders-quantstamp-nifty_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/60495-locked-funds-when-fulfilling-seaport-orders-quantstamp-nifty.md -->
<!-- date: 2024-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — fulfilling a two-item offer locks **500 SIDE** in seller financing |
| **Protocol** | NiftyApes `SellerFinancing` |
| **Vulnerable code** | `fulfillOrder` pulls every offer item and forwards only WETH |
| **Bug class** | Non-WETH offer tokens have no withdraw path |
| **Finding** | Quantstamp (Michael Boyle) — NiftyApes seller financing · id 60495 |
| **Report** | [Quantstamp NiftyApes](https://certificate.quantstamp.com/full/nifty-apes-seller-financing/edbc671f-08c9-44ab-b24c-c3807c9ef43d/index.html) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/60495-locked-funds-when-fulfilling-seaport-orders-quantstamp-nifty.md) |
| **Status** | Fixed by requiring a single offer item. Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`_validateSaleOrder` checks that the first offer item is WETH. It does not require `offer.length == 1`.

The seller fulfills an order whose offer is **1 WETH** plus **500 SIDE**. The contract pulls both. It forwards only the **1 WETH** to the buyer. **500 SIDE** remains in the contract, and there is no withdraw. The seller's SIDE balance is 0.

The control rejects `offer.length != 1` before any pull. The seller keeps **500 SIDE**.

## The vulnerable code

```solidity
for (uint256 i; i < offer.length; i++) {
    // @> VULN: every offer item is pulled; only WETH is forwarded
    Token(offer[i].token).transferFrom(msg.sender, address(this), offer[i].amount);
}
weth.transfer(BUYER, wethOut);
```

## Preconditions

- The seller holds **1 WETH** and **500 SIDE** and has approved the financing contract.
- The order's first offer item is the WETH leg. A second item is SIDE.
- The contract forwards only WETH.

## Attack walkthrough

1. Build an offer of `[WETH 1, SIDE 500]`.
2. `fulfillOrder` validates the WETH leg and does not check the length.
3. The loop pulls both tokens.
4. **1 WETH** is sent to the buyer.
5. The financing contract still holds **500 SIDE**.

Control: `offer.length == 1` fails, and the seller still holds **500 SIDE**.

## Diagrams

```mermaid
flowchart TD
  A["Offer is 1 WETH plus 500 SIDE"] --> B["Validation checks only the first item"]
  B --> C["Both tokens are pulled into seller financing"]
  C --> D["Only the 1 WETH is forwarded to the buyer"]
  D --> E["500 SIDE has no withdraw path"]
  E --> F["The seller balance of SIDE is 0"]
```

## Impact

The seller loses **500 SIDE**. The buyer receives the **1 WETH** they were quoted. The SIDE balance stays in seller financing.

## Remediation

In `_validateSaleOrder`, require `order.parameters.offer.length == 1` so the only pulled token is the WETH leg.

## Fix

**Require the WETH leg to be the only Seaport offer item.** `_validateSaleOrder` gets one
more check, `require(offer.length == 1, "InvalidOfferLength")`, after the existing WETH checks.
Nothing else changes: same storage, same functions, same pull loop. This is the fix NiftyApes
shipped ([commit 9640068](https://github.com/NiftyApes/sellerfinancing-contracts/commit/9640068555ab08295853e53a1bf1e4d47e21227a),
PR #29, "add seaport order validation for only one order.offer item").

```diff
     function _validateSaleOrder(OfferItem[] memory offer, uint256 wethOut) internal view {
         require(offer.length >= 1, "offer");
         require(offer[0].token == address(weth), "weth");
         require(offer[0].amount == wethOut && wethOut > 0, "weth amount");
+        require(offer.length == 1, "InvalidOfferLength"); // FIX: the WETH leg must be the only offer item
     }
```

**Why it stops the exploit.** The attack needs a second offer item that the loop pulls but
nothing forwards. The order `[WETH 1, SIDE 500]` passes the WETH checks and then fails the new
length check, so `fulfillOrder` reverts with `InvalidOfferLength` before the loop pulls
anything. The seller keeps its **500 SIDE** and **1 WETH**, and the financing contract holds
nothing. A single-item WETH order is still filled as before.

**Provenance.** Quantstamp recommended checking that `order.parameters.offer` has length 1 in
`_validateSaleOrder()`; the report marks the finding Fixed in commit `9640068`. That commit adds
`if (order.parameters.offer.length != 1) revert InvalidOfferLength(order.parameters.offer.length, 1);`
right after the `offer[0]` token check. The PoC's model uses `require` strings, so the patch
uses a `require` with the same name at the end of the WETH checks.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/60495-locked-funds-when-fulfilling-seaport-orders-quantstamp-nifty.sol](patch/src/test/60495-locked-funds-when-fulfilling-seaport-orders-quantstamp-nifty.sol);
[test/60495-locked-funds-when-fulfilling-seaport-orders-quantstamp-nifty_patch.sol](test/60495-locked-funds-when-fulfilling-seaport-orders-quantstamp-nifty_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_locks_the_non_weth_offer` (control, original code) | PASS: 500 SIDE stays in seller financing, the buyer gets 1 WETH, the seller's SIDE balance is 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `InvalidOfferLength`; the seller keeps 500 SIDE and 1 WETH, the financing contract holds 0 of either |
| `test_patched_singleWethOfferStillFills` (functionality) | PASS: a one-item 1 WETH order is pulled from the seller and forwarded to the buyer |
| `test_patched_existingChecksUnchanged` (functionality) | PASS: an empty offer, a non-WETH first item and a wrong WETH amount still revert with `offer`, `weth` and `weth amount` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the length check that rejects
the two-item order.

## Sources

- [AuditVault finding 60495](https://github.com/Auditware/AuditVault/blob/main/findings/60495-locked-funds-when-fulfilling-seaport-orders-quantstamp-nifty.md)
- [Quantstamp NiftyApes certificate](https://certificate.quantstamp.com/full/nifty-apes-seller-financing/edbc671f-08c9-44ab-b24c-c3807c9ef43d/index.html)

### Taxonomy

- `severity/high`
- `vuln/dos/frozen-funds` · `vuln/input-validation/missing`
