# StakedCapAdapter prices a 10 ether vault at zero and the assets are taken for free

> **Vulnerability classes:** `vuln/arithmetic/decimal-mismatch` · `vuln/logic/price-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61540-wrong-captokendecimals-value-used-in-stakedcapadapterprice-c.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 10 ether of underlying, bought at a reported price of 0 |
| **Vulnerable contract** | `StakedCapAdapter.price` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Decimal count used as the share amount |

## TL;DR

The vault has 1000 ether shares and 10 ether of assets, so one full share is worth 0.01 underlying. `price` passes `decimals()` (18) into `convertToAssets` and divides by 18. `convertToAssets(18)` rounds to 0, the adapter returns 0, and the buyer pays 0 for the shares and redeems all 10 ether. `priceFixed` uses `10 ** decimals` and returns 1000000, which is the 8-decimal price of 0.01.

## Background

Trail of Bits' May 2025 review of CAP Labs' Covered Agent Protocol. The quoted `StakedCapAdapter.price` stores `IERC20Metadata(capToken).decimals()` and passes that integer to `convertToAssets`, then divides by it. Current cap-contracts uses `10 ** decimals` in that slot. The two mistakes cancel on a perfectly linear sample and diverge when `convertToAssets(18)` rounds to 0, which is this vault.

## The vulnerable code

```solidity
uint256 capTokenDecimals = ERC20Min(capToken).decimals(); // @> VULN: 18, not 10**18
// FIX: capTokenDecimals = 10 ** ERC20Min(capToken).decimals()
uint256 pricePerFullShare = StakedVault(asset_).convertToAssets(capTokenDecimals);
latestAnswer = latestAnswer * pricePerFullShare / capTokenDecimals;
```

The change that removes the harm:

```diff
- uint256 capTokenDecimals = ERC20Min(capToken).decimals();
+ uint256 capTokenDecimals = 10 ** uint256(ERC20Min(capToken).decimals());
```

## Root cause

`convertToAssets` is `shares * totalAssets / totalSupply`. Eighteen wei of shares against 1000 ether of supply is zero assets. The following division by 18 cannot recover the ratio. Sampling `10 ** 18` shares returns 0.01 ether of assets per share.

## Preconditions

- Underlying price from the oracle is 1e8.
- The vault's own share balance is 1000 ether and it holds 10 ether of underlying.
- The sale charges `shares * price / 1e8`.

## Attack walkthrough

1. `price` loads decimals 18.
2. `convertToAssets(18)` is 0 and the returned price is 0.
3. `priceFixed` returns 1000000.
4. `buy` at price 0 transfers 10 ether of underlying to the buyer and records a payment of 0.

## Diagrams

```mermaid
flowchart TD
    A["Vault has 1000 shares and 10 assets"] --> B["VULN convertToAssets is called with 18"]
    B --> C["Sample rounds to 0 and the price is 0"]
    C --> D["Buyer pays 0 and receives 10 ether of underlying"]
    B --> E["Control uses 10 to the 18 and the price is 1000000"]
```

## Impact

The buyer receives 10 ether of underlying without paying. A price of 1000000 would have charged for the 0.01 underlying per share.

## Remediation

Set `capTokenDecimals` to `10 ** decimals` before both `convertToAssets` and the division, which is the formula in the current `StakedCapAdapter`.

## Fix

**Load the decimal scaling factor in StakedCapAdapter.price.** `price` now sets `capTokenDecimals` to `10 ** decimals()` instead of the raw decimal count. `convertToAssets` is sampled with one full share and the result is divided by that same scale. Storage layout and the external interface are unchanged. This is the fix CAP Labs shipped ([commit c5e4518](https://github.com/cap-labs-dev/cap-contracts/commit/c5e4518293362a6dc15002480c36418d0d39aee8), PR #105).

```diff
-        uint256 capTokenDecimals = ERC20Min(capToken).decimals(); // @> VULN: 18, not 10**18
+        uint256 capTokenDecimals = 10 ** ERC20Min(capToken).decimals();
```

**Why it stops the exploit.** The attack needs `price` to return 0 so `buy` records a payment of 0 and transfers the vault's 10 ether of underlying. With the fix, `capTokenDecimals` is 1e18, `convertToAssets(1e18)` returns 0.01 ether, and `price` returns 1000000. The same `run()` still calls `buy` at that price, then `require(wrongPrice == 0, "zero price")` reverts, so the whole call is rolled back: the vault keeps its 10 ether of underlying and 1000 ether of shares, and the attacker receives nothing.

**Provenance.** Trail of Bits TOB-CAP-17 recommended using the scaling factor instead of the decimal count. CAP Labs applied that in [PR #105](https://github.com/cap-labs-dev/cap-contracts/pull/105) (`uint256 capTokenDecimals = 10 ** IERC20Metadata(capToken).decimals();`); the Trail of Bits fix review records TOB-CAP-17 as resolved there. The patch is that one-line change, with `ERC20Min` in place of `IERC20Metadata`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61540-wrong-captokendecimals-value-used-in-stakedcapadapterprice-c.sol](patch/src/test/61540-wrong-captokendecimals-value-used-in-stakedcapadapterprice-c.sol); [test/61540-wrong-captokendecimals-value-used-in-stakedcapadapterprice-c_patch.sol](test/61540-wrong-captokendecimals-value-used-in-stakedcapadapterprice-c_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_zero_price_redeems_underlying` (control, original code) | PASS: `price` returns 0, `buy` records paid 0, attacker receives 10 ether of underlying |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `zero price`; vault keeps 10 ether of underlying and 1000 ether of shares |
| `test_patched_priceAndBuyStillWork` (adapter still prices and the vault still sells) | PASS: `price` and `priceFixed` return 1000000; `buy` at that price records paid 10 ether and transfers 10 ether of underlying |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed adapter. "Go to the fix" stops on the line that loads `10 ** decimals()` instead of `18`.

## How to reproduce

```bash
cd 61540-wrong-captokendecimals-value-used-in-stakedcapadapterprice-c_exp
forge test -vv
```

`test_exploit` is the harm. The control test is the guarded path. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61540-wrong-captokendecimals-value-used-in-stakedcapadapterprice-c.md
- Trail of Bits review: https://github.com/trailofbits/publications/blob/master/reviews/2025-05-caplabs-coveredagentprotocol-securityreview.pdf
- Fixed source: https://github.com/cap-labs-dev/cap-contracts/blob/main/contracts/oracle/libraries/StakedCapAdapter.sol
