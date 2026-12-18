# Funding is paid in vBase instead of UA

> **Vulnerability classes:** vuln/logic/incorrect-calculation · vuln/logic/accounting

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/17366-funding-payments-are-made-in-the-wrong-token-trailofbits-inc.md -->
<!-- date: 2022-09 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Alice receives 0.05 vBase and 0 UA instead of 1,000 UA |
| **Vulnerable contract** | `ClearingHouse._settleUserFundingPayments` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2022-09 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | vBase funding notional is settled without the index conversion into UA |

## TL;DR

`_getFundingPayments` returns funding rate times the vBase position. For Alice's 1 vBase short and a 0.05 cumulative gap, that is 0.05 vBase. `_settleUserFundingPayments` passes that number to `settlePnL` with no `indexPrice`. The index is 20,000 UA per vBase, so she is owed 1,000 UA. She is minted 0.05 vBase and her UA balance stays 0. The control multiplies by the index first and mints 1,000 UA, with no vBase.

## The vulnerable code

```solidity
if (fundingPayments != 0) {
    // @> VULN: fundingPayments is vBase notional and is not multiplied by indexPrice
    vault.settlePnL(account, fundingPayments);
}
```

The figure comes from:

```solidity
upcomingFundingPayment = upcomingFundingRate * vBaseAmountToSettle / 1e18;
```

`upcomingFundingRate` is unitless. `vBaseAmountToSettle` is vBase. The product is vBase. `settlePnL` is the UA ledger in the reviewed code. This reduction mints that unconverted figure as vBase, which is token A, and mints none of token B.

## Root cause

A funding rate times a vBase amount is not a UA amount. The index price is the missing factor. The clearing house never reads it before settlement, so the user's quote balance is wrong by that factor. Here the factor is 20,000.

## Preconditions

- One market. Alice is short 1 vBase (`1e18`). Her stored cumulative funding is 0. The market cumulative is 0.05 (`0.05e18`).
- Index price is 20,000 UA per vBase (`20000e18`).
- Settlement runs on exit, which is the path the review describes.

## Attack walkthrough

1. `settle` sums `settleTrader` ([output.txt](output.txt)). The short is paid `globalCum - userCum`, which is 0.05, times the 1 vBase position. The product is 0.05 vBase.
2. `settlePnL` is called with `50000000000000000` and no index multiplication.
3. The vault mints 0.05 vBase to Alice. Her UA balance is 0.
4. `0.05 * 20,000 = 1,000`. The UA she should have received is `1000000000000000000000` base units.
5. Control: the vault multiplies the same 0.05 vBase by the index and mints 1,000 UA. Her vBase balance stays 0.

## Diagrams

```mermaid
flowchart TD
    Short[Alice settles a 1 vBase short] --> Rate[Funding is 0.05 vBase at an index of 20000]
    Rate --> Raw[settlePnL is called with the raw 0.05 figure]
    Raw --> Wrong[Alice receives 0.05 vBase and 0 UA]
    Wrong --> Owed[That figure times the index is 1000 UA]
    Owed --> Fix[The control pays those 1000 UA]
```

## Impact

Alice receives 0.05 vBase (token A, `50000000000000000` base units) and 0 UA (token B). The index-converted payment is 1,000 UA. She is short 1,000 UA relative to the quote asset the funding payment is supposed to be denominated in. The control pays that 1,000 UA and no vBase.

## Remediation

Convert the vBase funding figure with `indexPrice` before `settlePnL`, and credit UA:

```diff
-vault.settlePnL(account, fundingPayments);
+vault.settlePnL(account, fundingPayments * indexPrice / 1e18);
```

## Fix

**Convert each market's vBase funding to UA with its index price before settlePnL.** In
`_settleUserFundingPayments`, each market's `settleTrader` figure is multiplied by that market's
`indexPrice()` before it is added to `fundingPayments`, so the sum handed to `vault.settlePnL` is a
UA amount. `settlePnL` credits UA. The perpetual, the storage layout and the interfaces are unchanged.

```diff
     function settlePnL(address account, int256 fundingPayments) external virtual {
         require(msg.sender == clearingHouse, "ch");
         if (fundingPayments > 0) {
-            vBase.mint(account, uint256(fundingPayments));
+            ua.mint(account, uint256(fundingPayments)); // FIX: settlePnL credits the UA ledger
         }
     }
```

```diff
         for (uint256 i = 0; i < numMarkets;) {
-            fundingPayments += perpetual.settleTrader(account);
+            fundingPayments += perpetual.settleTrader(account) * perpetual.indexPrice() / 1e18; // FIX: vBase x index = UA
             unchecked {
                 ++i;
             }
         }
         if (fundingPayments != 0) {
-            // @> VULN: fundingPayments is vBase notional and is not multiplied by indexPrice
+            // FIX: fundingPayments is now UA: each market's vBase funding was multiplied by its indexPrice
             vault.settlePnL(account, fundingPayments);
         }
```

**Why it stops the exploit.** `settleTrader` still returns 0.05 vBase for Alice's 1 vBase short
and the 0.05 cumulative gap. The clearing house now multiplies it by the 20,000 UA index:
0.05 × 20,000 = 1,000 UA, and the vault credits 1,000 UA and no vBase. The run's check that Alice
holds the unconverted 0.05 vBase (`require(vBase.balanceOf(ALICE) == VBASE_PAID, "token A")`)
reverts with `token A` and the run is rolled back. Settled directly after the revert, the same
funding pays her 1,000 UA and 0 vBase.

**Provenance.** Trail of Bits' recommendation for TOB-INC-6: convert vBase amounts to UA with
`vBase.indexPrice()` before `vault.settlePnL`. The report has no fix log for this finding.
Increment's released code takes a different route to the same units:
[`Perpetual._updateFundingRate`](https://github.com/Increment-Finance/increment-protocol/blob/0d0f0af4bce02bdaa38510e5607d735554bf58e2/contracts/Perpetual.sol#L1050)
quotes the premium as `marketTwap - oracleTwap`, a UA-per-vBase price difference, where the
audited commit divided it by `oracleTwap`
([L1051 at 9e63bd0](https://github.com/Increment-Finance/increment-protocol/blob/9e63bd07e2df28ab8e14e6698d6c365e22ddcd22/contracts/Perpetual.sol#L1051)),
so rate × vBase is already UA when funding accrues. This reduction has no accrual function (the
cumulative rate is a constructor input), so the patch converts at settlement as recommended, and
inside the loop rather than on the summed figure as the Remediation above shows, because each
market has its own index. The reduction's `Vault.settlePnL` stands for the unit by minting vBase;
on its own, the conversion would mint 1,000 vBase. The patch therefore also makes it credit UA,
the ledger the reviewed `Vault.settlePnL` updates.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/17366-funding-payments-are-made-in-the-wrong-token-trailofbits-inc.sol](patch/src/test/17366-funding-payments-are-made-in-the-wrong-token-trailofbits-inc.sol);
[test/17366-funding-payments-are-made-in-the-wrong-token-trailofbits-inc_patch.sol](test/17366-funding-payments-are-made-in-the-wrong-token-trailofbits-inc_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_pays_vbase_instead_of_1000_ua` (control, original code) | PASS: Alice paid 0.05 vBase and 0 UA; 1,000 UA owed |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `token A`, nothing paid; settled directly, Alice gets 1,000 UA and 0 vBase |
| `test_patched_fundingSettlesInUaAtTheIndex` (functionality) | PASS: a 2 vBase short with a 0.01 gap at an index of 1,500 is paid 30 UA; a second settle pays nothing |
| `test_patched_settlePnLStillRestricted` (functionality) | PASS: a caller other than the clearing house reverts with `ch`, nothing minted |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed clearing house. "Go to the fix" stops on the line that multiplies the
0.05 vBase by the 20,000 index.

## How to reproduce

```bash
cd evm-hack-registry/17366-funding-payments-are-made-in-the-wrong-token-trailofbits-inc_exp
forge test -vv
```

## Sources

- [AuditVault finding 17366](https://github.com/Auditware/AuditVault/blob/main/findings/17366-funding-payments-are-made-in-the-wrong-token-trailofbits-inc.md)
- [Trail of Bits, Increment Protocol review, September 2022](https://github.com/trailofbits/publications/blob/master/reviews/2022-09-incrementprotocol-securityreview.pdf) (`contracts/ClearingHouse.sol`, `contracts/Perpetual.sol`)
- [Synthetic](test/17366-funding-payments-are-made-in-the-wrong-token-trailofbits-inc.sol)
