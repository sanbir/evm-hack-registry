# Cork: emptyReservePartial returns 0 and the last LV redeem locks 10 RA

> **Vulnerability classes:** vuln/logic/state-update · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41476-h-2-flashswaprouteremptyreserve-and-flashswaprouteremptyrese.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 10 RA stays in the vault. The holder's redeem reverts |
| **Vulnerable contract** | `FlashSwapRouter.emptyReservePartial` |
| **Attacker EOA** | `0x0000000000000000000000000000000000414761` (the LV holder) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | The emptied amount is reported as the reserve left behind |

## TL;DR

`emptyReservePartial` transfers the DS reserve out and then returns `dsPos.reserve`, which is 0 when the reserve was fully emptied. The last LV redeem had a DS reserve equal to the CT balance, so the correct sell amount is 0. The 0 return makes `ctSellAmount` the entire CT balance. That transfer reverts after the CT was already burned for the paired redeem, and the 10 RA deposit stays in the vault. Returning the emptied amount pays the 10 RA back.

## Background

Sherlock's August 2024 Cork Protocol contest, issue 68 (H-2). `VaultLib._redeemCtDsAndSellExcessCt` uses the return value of `emptyReservePartial` as the DS that was taken. The protocol later changed the function to return the amount that was emptied.

## The vulnerable code

```solidity
dsPos.ds.transfer(to, amount);
dsPos.reserve -= amount;
// @> VULN: returns the leftover reserve, which is 0 after a full empty
reserve = dsPos.reserve;
lastReturned = reserve;
```

Via IR keeps the store of that return value on `lastReturned`. The caller reads 0.

## Root cause

The function's name and the callers both mean "how much was emptied". The implementation returns the balance after the subtraction. A full empty is indistinguishable from "nothing was reserved".

## Preconditions

- The DS reserve and the vault's CT balance are both 10 ether, the last-redeem case in the report.
- The holder deposits 10 RA and then calls `redeemEarly` in the same transaction.

## Attack walkthrough

1. The holder deposits 10 RA. The vault balance becomes 10 RA.
2. `redeemEarly` reads a reserve of 10 and a CT balance of 10, so `redeemAmount` is 10.
3. `emptyReservePartial` moves 10 DS and returns 0.
4. The vault burns 10 CT for the paired redeem, then computes `ctSellAmount` as 10 and tries to transfer 10 more CT.
5. The transfer reverts. The deposit call already committed, so the vault still holds 10 RA and the holder holds 0.
6. The fixed function returns `amount` instead of the leftover. `ctSellAmount` is 0 and the holder receives the 10 RA.

## Diagrams

```mermaid
flowchart TD
    A["Holder deposits 10 RA"] --> B["DS reserve equals the CT balance"]
    B --> C["emptyReservePartial transfers 10 DS"]
    C --> D["VULN: the return value is the leftover 0"]
    D --> E["The vault tries to sell every CT token"]
    E --> F["The redeem reverts and 10 RA stays in the vault"]
```


## Fix

**Return the emptied DS amount from emptyReservePartial.** `emptyReservePartial` returns `amount`, the DS it just transferred, and stores that same amount in `lastReturned`. The storage layout and the function's arguments are unchanged. `emptyReservePartialFixed` is left as it was.

```diff
     function emptyReservePartial(uint256 amount, address to) external returns (uint256 reserve) {
         dsPos.ds.transfer(to, amount);
         dsPos.reserve -= amount;
-        // @> VULN: returns the leftover reserve, which is 0 after a full empty
-        reserve = dsPos.reserve;
-        lastReturned = reserve;
+        // return the DS that was emptied, not the reserve left behind
+        reserve = amount;
+        lastReturned = amount;
     }
```

**Why it stops the exploit.** The last redeem passes a `redeemAmount` of 10 ether into `emptyReservePartial`. The patched return is 10 ether, so `ctSellAmount` is 0 and the vault transfers its 10 RA back to the holder. `run()` still requires the redeem to have reverted (`require(redeemReverted, "revert")`). That check fails, the call reverts, and the deposit is rolled back: the vault holds 0 RA and the holder still has 10 ether. A partial empty of 4 ether returns 4 ether and leaves a reserve of 6 ether.

**Provenance.** This is the return-value fix Cork shipped in [Depeg-swap PR 59](https://github.com/Cork-Technology/Depeg-swap/pull/59) (merge `11c0d58`). `DsFlashSwaplibrary.emptyReservePartial` returns `emptied = amount`, and `VaultLibrary._redeemCtDsAndSellExcessCt` sells `ammCtBalance - redeemAmount` instead of the leftover return. The same PR decrements the reserve before the transfer and applies an exchange rate in `lvRedeemRaWithCtDs`. This model has no exchange rate and its token cannot call back, so the patch is only the return. With the return equal to the `redeemAmount` passed in, `ctSellAmount` matches the shipped caller formula. `emptyReservePartialFixed` is the original control helper and is not changed.

**Verified with Foundry.** The patched copy is [patch/src/test/41476-h-2-flashswaprouteremptyreserve-and-flashswaprouteremptyrese.sol](patch/src/test/41476-h-2-flashswaprouteremptyreserve-and-flashswaprouteremptyrese.sol). [test/41476-h-2-flashswaprouteremptyreserve-and-flashswaprouteremptyrese_patch.sol](test/41476-h-2-flashswaprouteremptyreserve-and-flashswaprouteremptyrese_patch.sol) runs the same `Exploit` against it.

```bash
cd 41476-h-2-flashswaprouteremptyreserve-and-flashswaprouteremptyrese_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_last_redeem_reverts_and_locks_ra` (control, original code) | PASS: redeem reverts, vault holds 10 ether RA, holder holds 0 |
| `test_control_returning_the_emptied_amount_pays_ra` (control, original `emptyReservePartialFixed`) | PASS: holder receives 10 ether, vault holds 0 |
| `test_patched_exploitBlocked` (same `run()`, patched code) | PASS: `run()` reverts with `revert`; vault holds 0 RA, holder keeps 10 ether, reserve stays 10 ether |
| `test_patched_lastRedeemPaysRa` (functionality) | PASS: a 4 ether partial empty returns 4 ether and leaves 6 ether reserved; `redeemEarly` pays the 10 ether deposit back and `lastReturned` is 10 ether |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same `run()` against the fixed router. "Go to the fix" stops on `lastReturned = amount`, the store of the 10 DS that was emptied.
