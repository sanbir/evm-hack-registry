# Buck Labs — mint price skips the oracle check

> **Vulnerability classes:** vuln/oracle/missing-circuit-breaker · vuln/oracle/price-manipulation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64791-mint-pricing-bypasses-oracle-validation-spearbit-none-buck-l.md -->
<!-- date: 2026-01 -->

## Key info

| | |
|---|---|
| **Protocol** | Buck Labs |
| **Finding** | Spearbit, January 2026, AuditVault 64791 |
| **Vulnerable code** | `OracleAdapter._fetchPriceView` / `_tryRedstone` |
| **Harm** | 100 USDC mints 100 CAP. The Pyth oracle price allows 50. |
| **Chain** | local synthetic |

**AuditVault taxonomy:** lang/solidity · sector/options · sector/oracle · platform/spearbit · severity/high · genome: missing-circuit-breaker · single-source · oracle-freshness

## TL;DR

Mint pricing calls the view-only oracle path. That path returns the first fresh feed and does not compare it with the second. Redstone is fresh at 1e18. Pyth, the oracle price, is fresh at 2e18. A mint of 100 USDC therefore issues 100 CAP. The same payment at the oracle price issues 50. The checked adapter returns the higher of the two fresh prices, so the control mint uses 2e18 and issues 50.

## The vulnerable code

The view body from the review. Both feeds are fresh. The first one wins:

```solidity
function _fetchPriceView() internal view returns (uint256 price, uint256 updatedAt) {
    (uint256 redstonePx, uint256 redstoneTime, bool redstoneFresh) = _tryRedstone();
    if (redstoneFresh) return (redstonePx, redstoneTime);
    (uint256 pythPx, uint256 pythTime, bool pythFresh) = _tryPyth();
    if (pythFresh) return (pythPx, pythTime);
    return (lastGoodPrice, lastGoodPriceTime);
}

function _tryRedstone() internal view returns (uint256 price, uint256 updatedAt, bool fresh) {
    return (redstonePrice, block.timestamp, true); // @> VULN: first fresh oracle, no Pyth cross-check
}
```

`LiquidityWindow.mint` divides the USDC taken in by that price:

```solidity
(uint256 price,) = oracle.latestPrice();
tokensOut = usdcIn * 1e18 / price;
```

The control adapter does not use this path. Its `latestPrice` is the higher of the two fresh feeds.

## Root cause

`latestPrice` is a view. It never updates a circuit breaker and it never requires the two feeds to agree. The first `if (redstoneFresh)` returns immediately, so a depressed but still-fresh primary price is what mint divides by. Pyth at 2e18 is ignored for the whole mint.

## Preconditions

Redstone price is 1e18. Pyth price is 2e18. Both reads report `fresh = true` at the current block timestamp, so no warp is required. The payer has 100 USDC and approves the window. `lastGoodPrice` is the Pyth price, but the view path never reaches it.

## Attack walkthrough

1. Mint 100 USDC to the payer and approve the window.
2. Call `mint(100 USDC)`. The window calls `latestPrice`.
3. `_tryRedstone` returns 1e18 and fresh. `_fetchPriceView` returns that pair and does not read Pyth.
4. `tokensOut = 100e18 / 1e18 = 100` CAP. The window pulls 100 USDC and mints 100 CAP.
5. The oracle allowance is `100e18 / pythPrice = 50` CAP. 100 is greater than 50.

The control wires `OracleAdapterChecked`. `latestPrice` returns 2e18, the higher fresh price. The same `mint(100 USDC)` issues 50 CAP.

## Diagrams

```mermaid
flowchart TD
    A["Payer approves 100 USDC"] --> B["Window calls the view-only latestPrice"]
    B --> C["Redstone is fresh at 1e18"]
    C --> D["View path returns Redstone and does not read Pyth"]
    D --> E["100 USDC divided by 1e18 mints 100 CAP"]
    E --> F["Pyth oracle price of 2e18 would mint 50 CAP"]
    F --> G["Payer receives 50 CAP more than the oracle allows"]
```

## Impact

The payer spends 100 USDC and receives 100 CAP. At the oracle price of 2e18 those 100 USDC are only entitled to 50 CAP. The extra 50 CAP is the reserve the review describes: minting at the unvalidated lower price takes more tokens than the cross-checked oracle allows. The control mint, using that oracle price, issues 50 and stops there.

## Remediation

Do not price mints off the first fresh feed. Compare Redstone and Pyth and use a price that cannot undercut the higher fresh feed, which is what `OracleAdapterChecked.latestPrice` does. The review's other option is a view that reverts when the feeds diverge. Either one stops this mint at 50 CAP.

## Fix

**Cross-check Redstone against Pyth before the view path returns a price.** `_fetchPriceView`
now reads both feeds. When both are fresh, they must agree within `MAX_DEVIATION_BPS` (2%) before
Redstone is returned; otherwise `latestPrice` reverts with `ORACLE_DIVERGENCE`. When only one feed
is fresh, the fallback order is unchanged. The patch adds one constant and changes no storage
variable, no interface and nothing in `LiquidityWindow`.

```diff
     function _tryRedstone() internal view returns (uint256 price, uint256 updatedAt, bool fresh) {
-        return (redstonePrice, block.timestamp, true); // @> VULN: first fresh oracle, no Pyth cross-check
+        return (redstonePrice, block.timestamp, true);
     }
 
     function _tryPyth() internal view returns (uint256 price, uint256 updatedAt, bool fresh) {
         return (pythPrice, block.timestamp, true);
     }
 
+    /// @dev FIX: two fresh feeds must agree within this tolerance before either is used.
+    uint256 internal constant MAX_DEVIATION_BPS = 200;
+
     function _fetchPriceView() internal view returns (uint256 price, uint256 updatedAt) {
         (uint256 redstonePx, uint256 redstoneTime, bool redstoneFresh) = _tryRedstone();
-        if (redstoneFresh) return (redstonePx, redstoneTime);
         (uint256 pythPx, uint256 pythTime, bool pythFresh) = _tryPyth();
+        if (redstoneFresh && pythFresh) {
+            (uint256 lo, uint256 hi) = redstonePx < pythPx ? (redstonePx, pythPx) : (pythPx, redstonePx);
+            require((hi - lo) * 10_000 <= hi * MAX_DEVIATION_BPS, "ORACLE_DIVERGENCE"); // FIX: cross-check Pyth
+        }
+        if (redstoneFresh) return (redstonePx, redstoneTime);
         if (pythFresh) return (pythPx, pythTime);
         return (lastGoodPrice, lastGoodPriceTime);
     }
```

**Why it stops the exploit.** The attack needs `mint` to divide by Redstone's 1e18 while Pyth, also
fresh, says 2e18. The patched view reads Pyth before returning anything: the gap is 1e18, 50% of
the higher price, far above the 2% tolerance, so `latestPrice` reverts with `ORACLE_DIVERGENCE`.
The revert unwinds the whole run: 0 CAP is minted (100 on the original code) and no USDC
reaches the window. With feeds that agree, mint works as before.

**Provenance.** Spearbit recommended a view validation that compares Redstone and Pyth and returns a
safe price without relying on a latched circuit breaker, or else calling `refreshPrice` in the mint
path with a breaker that can latch in its own transaction. Buck Labs fixed the finding in commit
`f40ce28`, which is not public. Per the fix review it replaced the V4 adapter with
`OracleAdapterV5`
([buck-v2 `src/oracle/OracleAdapterV5.sol`](https://github.com/buck-labs/buck-v2/blob/master/src/oracle/OracleAdapterV5.sol)):
one Redstone, then internal price, then `lastGoodPrice` path, with no Pyth feed and no circuit
breaker. That fix removes the second feed instead of validating against it, so in this two-feed
model it would still mint 100 CAP. The patch follows the recommendation instead: when the feeds
disagree, the safe answer is no price, which holds for mints and refunds alike. The 2% tolerance is
ours, because the V4 divergence threshold is not public; any tolerance below 50% blocks this gap.
The Remediation section above calls a reverting view the review's other option; the review's
second option is actually the latched `refreshPrice` circuit breaker.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64791-mint-pricing-bypasses-oracle-validation-spearbit-none-buck-l.sol](patch/src/test/64791-mint-pricing-bypasses-oracle-validation-spearbit-none-buck-l.sol);
[test/64791-mint-pricing-bypasses-oracle-validation-spearbit-none-buck-l_patch.sol](test/64791-mint-pricing-bypasses-oracle-validation-spearbit-none-buck-l_patch.sol)
runs the same `Exploit` against it.

```bash
cd 64791-mint-pricing-bypasses-oracle-validation-spearbit-none-buck-l_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_view_path_mints_more_than_the_oracle_allows` (control, original code) | PASS: 100 USDC mints 100 CAP; the oracle price allows 50 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ORACLE_DIVERGENCE`; 0 CAP minted, the window holds 0 USDC |
| `test_patched_mintWorksWhenFeedsAgree` (functionality) | PASS: Redstone 1e18, Pyth 1.01e18; price 1e18, 100 USDC mints 100 CAP |
| `test_patched_mintAtOraclePrice` (functionality) | PASS: both feeds at 2e18; 100 USDC mints 50 CAP |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed adapter. "Go to the fix" stops on the divergence check that reverts.

## How to reproduce

```bash
cd 64791-mint-pricing-bypasses-oracle-validation-spearbit-none-buck-l_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/64791-mint-pricing-bypasses-oracle-validation-spearbit-none-buck-l.md
- Spearbit review: https://github.com/spearbit/portfolio/blob/master/pdfs/Buck-Labs-Spearbit-Security-Review-January-2026.pdf
- Reviewed files named in the report: `OracleAdapterV4.sol`, `PolicyManagerV2.sol`, `LiquidityWindowV2.sol`
- Fix noted by the report: commit `f40ce28`, where pricing uses one validated path
