# Term Finance accepts a bid whose price the collateral cannot cover

> **Vulnerability classes:** vuln/logic/price-calculation · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/26301-bid-price-not-accounted-for-in-isininitialcollateralshortfa.md -->
<!-- date: 1970-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 purchase tokens released against collateral that is 1000 short of the 2000 repurchase |
| **Vulnerable contract** | `TermAuctionBidLocker._isInInitialCollateralShortFall` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 1970-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Initial collateral check values the bid amount and ignores the bid price |

## TL;DR

`_isInInitialCollateralShortFall` asks the oracle for `usdValueOfTokens(purchaseToken, bidAmount)`. The submitted bid price is not applied. A bidder can post 1000 collateral for a 1000-token bid priced at 2, pass the check, and receive the 1000 purchase-token principal. The repurchase obligation is 2000, so the position is short 1000. Pricing the repurchase before the oracle call rejects the same bid and refunds the collateral.

## Background

Sigma Prime, Term Finance, `TermAuctionBidLocker.sol`. The report says the repurchase value on the shortfall check used only the bid amount, so a large bid could clear the auction without collateral for the interest. The fix on commit `e883f0e` includes the repurchase price.

## The vulnerable code

```solidity
Exp memory repurchasePriceUSDValue = termPriceOracle.usdValueOfTokens(
    purchaseToken,
    bidAmount
);
```

`lockBid` releases `bidAmount` of the purchase token when this check returns false.

## Root cause

The USD value passed into the comparison is the raw bid size. At a $1 oracle price that value is 1000, which is not greater than 1000 of collateral. The bid price of 2 would have made the repurchase 2000.

## Preconditions

- The locker holds purchase-token principal.
- The bidder can call `lockBid` with any price.
- Collateral is compared only with the unpriced amount.

## Attack walkthrough

1. The bidder approves 1000 collateral and calls `lockBid(1000, 2e18, 1000)`.
2. The shortfall helper calls the oracle with `bidAmount` and not `bidAmount * bidPrice / 1e18`.
3. The oracle returns 1000. Collateral is not strictly below that, so the bid is accepted.
4. The locker transfers 1000 purchase tokens to the bidder.
5. The true repurchase is 2000. The collateral gap is 1000.

## Diagrams

```mermaid
flowchart TD
    A["Bidder posts 1000 collateral for a 1000 bid at price 2"] --> B["VULN: oracle values bidAmount only"]
    B --> C["Repurchase is treated as 1000"]
    C --> D["Shortfall check passes"]
    D --> E["Locker releases 1000 purchase tokens"]
    B --> F["Control values bidAmount times price"]
    F --> G["2000 is above 1000 collateral so the bid is refunded"]
```

## Impact

The bidder receives 1000 purchase tokens while the collateral only covers half of the 2000 repurchase. Lenders are short 1000 on a position the auction should have refused. The priced control leaves the 1000 principal in the locker and returns the collateral.

## Remediation

Value `bidAmount * bidPrice / 1e18` before the shortfall comparison, which is what the retest of commit `e883f0e` describes.

## Fix

**Price the repurchase before the initial collateral check.** `_isInInitialCollateralShortFall` names the bid price and passes `bidAmount * bidPrice / 1e18` to `usdValueOfTokens`. Storage layout and the external interface stay the same. `TermAuctionBidLockerFixed` in the same file is unchanged.

```diff
-    /// Quoted check: repurchase USD value is `usdValueOfTokens(purchaseToken, bidAmount)`.
-    function _isInInitialCollateralShortFall(uint256 bidAmount, uint256, uint256 collateral)
+    /// Repurchase USD value is `usdValueOfTokens(purchaseToken, bidAmount * bidPrice / 1e18)`.
+    function _isInInitialCollateralShortFall(uint256 bidAmount, uint256 bidPrice, uint256 collateral)
         external
         view
         returns (bool)
     {
         require(msg.sender == address(this), "only self");
-        // @> VULN: repurchase USD value uses bidAmount and ignores the submitted bid price
-        Exp memory repurchasePriceUSDValue = termPriceOracle.usdValueOfTokens(purchaseToken, bidAmount);
+        // FIX: price the repurchase (bidAmount * bidPrice / 1e18) before the oracle call
+        Exp memory repurchasePriceUSDValue = termPriceOracle.usdValueOfTokens(purchaseToken, bidAmount * bidPrice / 1e18);
         uint256 repurchase = repurchasePriceUSDValue.mantissa;
         bool shortfall = collateral < repurchase;
         return shortfall;
```

**Why it stops the exploit.** The attack posts 1000 collateral for a 1000-token bid at price 2. The repurchase is now 2000, so `collateral < repurchase` is true, `lockBid` refunds and returns false, and `run()` reverts with `accepted`. The attacker ends with 0 purchase tokens. The locker still holds its 1000, and the attacker still holds the 1000 collateral.

**Provenance.** Sigma Prime TRM-13 says the retest of commit `e883f0e` made `_isInInitialCollateralShortFall` take the repurchase price into account ([report](https://github.com/sigp/public-audits/blob/master/term-finance/term1/review.pdf)). That commit is not in the public `term-finance-contracts` history. From tag 0.5.25 on, the initial check still values only `bidAmount`, because the live bid price is a hash until reveal; the rate is applied later in `_isInMaintenanceCollateralShortFall` as `bidAmount * (1 + dayCountFraction * bidPrice)`. This model has no reveal step and no day-count fraction, and its price is the repurchase multiple the PoC already uses (price 2 is a 2000 repurchase). The patch applies that multiple before the oracle call. It is the same math as `TermAuctionBidLockerFixed`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/26301-bid-price-not-accounted-for-in-isininitialcollateralshortfa.sol](patch/src/test/26301-bid-price-not-accounted-for-in-isininitialcollateralshortfa.sol);
[test/26301-bid-price-not-accounted-for-in-isininitialcollateralshortfa_patch.sol](test/26301-bid-price-not-accounted-for-in-isininitialcollateralshortfa_patch.sol)
runs the same `Exploit` against it.

```bash
cd 26301-bid-price-not-accounted-for-in-isininitialcollateralshortfa_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_undercollateralized_bid_receives_principal` (control, original code) | PASS: the bidder receives 1000 purchase tokens, `released` is 1000, and the priced gap is 1000 |
| `test_control_priced_repurchase_rejects_bid` (original priced control) | PASS: the bid is rejected, the 1000 principal stays in the locker, and the 1000 collateral is refunded |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `accepted`; attacker purchase balance 0, locker keeps 1000000000000000000000, attacker keeps 1000000000000000000000 collateral |
| `test_patched_coveredRepurchaseReleasesPrincipal` (functionality) | PASS: 2000 collateral against a 1000 bid at price 2 is accepted; 1000000000000000000000 principal is released and 2000000000000000000000 collateral stays locked |
| `test_patched_shortfallRefundsCollateral` (functionality) | PASS: `lockBid` returns false; priced repurchase 2000000000000000000000, principal stays 1000000000000000000000, collateral refunded 1000000000000000000000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed locker. "Go to the fix" stops on the `usdValueOfTokens` call that now receives `bidAmount * bidPrice / 1e18`.

## How to reproduce

```bash
cd 26301-bid-price-not-accounted-for-in-isininitialcollateralshortfa_exp
forge test -vv
```

`test_undercollateralized_bid_receives_principal` asserts 1000 purchase tokens were released and the priced gap is 1000. `test_control_priced_repurchase_rejects_bid` asserts the bid is rejected, the principal stays in the locker, and the collateral is refunded.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/26301-bid-price-not-accounted-for-in-isininitialcollateralshortfa.md
- Report: https://github.com/sigp/public-audits/blob/master/term-finance/term1/review.pdf
