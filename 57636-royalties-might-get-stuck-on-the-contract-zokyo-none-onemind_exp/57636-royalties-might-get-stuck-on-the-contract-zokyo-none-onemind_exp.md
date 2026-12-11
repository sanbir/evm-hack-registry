# Onemind PlatformAuction: unpaid royalty is still subtracted from price

> **Vulnerability classes:** vuln/dos/frozen-funds
>
> **Reproduction:** faithful local reproduction of AuditVault 57636. After the collection owner is the zero address, the royalty is calculated and subtracted from price even though `_currencyTransfer` refuses to send it.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57636-royalties-might-get-stuck-on-the-contract-zokyo-none-onemind.md -->
<!-- date: 2022-10 -->

## Root cause

`_calculateRoyalty` returns `address(0)` when `collectionOwner` has been renounced. `_currencyTransfer` returns false for the zero address. `handleRoyalties` still subtracts the royalty from the price, so that value stays in the auction.

```solidity
bool sent = _currencyTransfer(receiver, royalty);
// @> VULN: royalty is subtracted from price even though it was not transferred
price -= royalty;
lastProceeds = price;
```

On a 1,000 SALE sale the royalty is 100 SALE. The seller receives 900 SALE. The auction keeps 100 SALE.

## Attack path

```mermaid
flowchart TD
    A["Collection owner is renounced to the zero address"] --> B["Buyer pays 1000 SALE"]
    B --> C["Royalty receiver is address 0"]
    C --> D["currencyTransfer returns false and sends nothing"]
    D --> E["Price is still reduced by 100 SALE"]
    E --> F["Seller gets 900 and 100 stays in the auction"]
```

## Impact

100 SALE of the buyer's payment is locked in the auction and the seller is short that amount. The fixed `handleRoyalties` subtracts the royalty only when the transfer succeeded, so the seller receives the full 1,000 SALE and the auction balance is 0.

## Fix

**Subtract the royalty from the price only when it was transferred.** In `handleRoyalties` the
unconditional `price -= royalty` becomes `if (sent) price -= royalty;`, using the result that
`_currencyTransfer` already returns. That is the only change: the storage layout, the interface,
`_calculateRoyalty` and `_currencyTransfer` are as before.

```diff
         bool sent = _currencyTransfer(receiver, royalty);
         lastRoyalty = royalty;
         lastSent = sent;
-        // @> VULN: royalty is subtracted from price even though it was not transferred
-        price -= royalty;
+        // FIX: subtract the royalty only when it was actually transferred
+        if (sent) price -= royalty;
         lastProceeds = price;
         return price;
     }
```

**Why it stops the exploit.** After the collection owner renounces, the royalty receiver is
`address(0)` and `_currencyTransfer` returns false without sending. With the fix `sent` is false,
so the 100 SALE royalty is not taken out of the price: `lastProceeds` stays 1,000 SALE and `settle`
pays the seller all of it, leaving 0 SALE in the auction. The run's check that the seller got only
900 SALE (`require(sellerGot == 900 ether, "seller")`) reverts with `seller` and the whole run is
rolled back. Settling the same 1,000 SALE sale after the revert pays the seller 1,000 SALE and the
auction keeps 0.

**Provenance.** Zokyo's recommendation: do not subtract the fee from the price when it was not
transferred because of the zero address. The re-audit comment in the
[Zokyo report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-10-18-Onemind.md)
records what Onemind shipped: the paid royalty is subtracted from the price only after a
successful royalty transfer, and a second round corrected `_currencyTransfer`, which first
returned true even when nothing was sent. Onemind's source is not public, so the patch applies
that change to this PoC's `handleRoyalties`. This PoC's `_currencyTransfer` already returns false
for the zero receiver, so it needs no change. The same report notes the same pattern in
`_handleFee` with a zero `feeConfig.treasury`; this PoC models only the royalty path.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57636-royalties-might-get-stuck-on-the-contract-zokyo-none-onemind.sol](patch/src/test/57636-royalties-might-get-stuck-on-the-contract-zokyo-none-onemind.sol);
[test/57636-royalties-might-get-stuck-on-the-contract-zokyo-none-onemind_patch.sol](test/57636-royalties-might-get-stuck-on-the-contract-zokyo-none-onemind_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_zero_royalty_receiver_sticks_royalty` (control, original code) | PASS: royalty 100 SALE not sent, seller got 900 SALE, 100 SALE stuck in the auction |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `seller`; settling the same sale pays the seller 1,000 SALE and leaves 0 SALE in the auction |
| `test_patched_royaltyStillPaidToOwner` (functionality) | PASS: with a live collection owner the owner gets 100 SALE, the seller 900 SALE, the auction 0 |
| `test_patched_salesBeforeAndAfterRenounceConserveFunds` (functionality) | PASS: a 1,000 SALE sale before and a 500 SALE sale after renouncing: owner 100, seller 1,400, auction 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed auction. "Go to the fix" stops on the line that subtracts the royalty
only when `sent` is true.

## PoC

```bash
cd 57636-royalties-might-get-stuck-on-the-contract-zokyo-none-onemind_exp
forge test -vv
```

## Sources

- AuditVault finding 57636
- Zokyo, Onemind, 2022-10-18: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-10-18-Onemind.md
