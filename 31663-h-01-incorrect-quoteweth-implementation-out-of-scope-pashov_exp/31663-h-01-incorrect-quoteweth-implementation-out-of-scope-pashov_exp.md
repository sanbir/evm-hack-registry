# Radiant: quoteWETH returns 10 where the WETH reserve says 100

> **Vulnerability classes:** vuln/logic/price-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/31663-h-01-incorrect-quoteweth-implementation-out-of-scope-pashov.md -->
<!-- date: 2024-03 -->

## Key info

| | |
|---|---|
| **Protocol** | Radiant |
| **Finding** | Pashov Radiant H-01, AuditVault 31663 |
| **Vulnerable code** | `UniswapPoolHelper.quoteWETH` |
| **Harm** | A 10 LP mint is quoted at 10 WETH and settled for 100 WETH. The fair quote is 100. The caller keeps 100 |
| **Chain** | local synthetic |

## TL;DR

`neededWeth` is `(rdnt * lpAmount) / lpTokenSupply`. The pool has 1000 WETH and 100 RDNT, and the LP supply is 100. Quoting 10 LP therefore returns 10. Using the WETH reserve returns 100. The zap charges the quote, 10, and releases the WETH value of that LP, 100. The caller ends holding 100. The control quotes with the WETH reserve and the charge is 100, so nothing is left over.

## The vulnerable code

```solidity
uint256 wethReserve = token0 != rdntAddr ? reserve0 : reserve1;
uint256 rdnt = token0 == rdntAddr ? reserve0 : reserve1;
uint256 lpTokenSupply = totalSupply;
fair = (wethReserve * lpAmount) / lpTokenSupply;
// @> VULN: neededWeth is taken from the RDNT reserve, not the WETH reserve
neededWeth = (rdnt * lpAmount) / lpTokenSupply;
quoted = neededWeth;
```

token0 is WETH, so `wethReserve` is reserve0 = 1000 and `rdnt` is reserve1 = 100. `lpAmount` is 10 and `lpTokenSupply` is 100.

| | WETH |
|---|---|
| Buggy quote | 10 |
| Fair quote | 100 |
| Charged | 10 |
| Released | 100 |

## Root cause

The numerator of `neededWeth` is the RDNT reserve. The comment and the variable name say WETH. The two reserves are not equal, so the quote is off by the reserve ratio, here 10x.

## Preconditions

token0 is the WETH token, so the ternary that selects `rdnt` picks reserve1. Reserves are 1000 and 100. Supply is 100. The caller asks to mint 10 LP. No price oracle and no timestamp.

## Attack walkthrough

1. The pool is funded with 1000 WETH. See [output.txt](output.txt).
2. The caller is funded with 10 WETH.
3. `zap(10)` calls `quoteWETH`. The stored quote is 10 and the fair value is 100.
4. The zap pulls 10 and transfers 100 back.
5. The caller holds 100.
6. The control's `quoteFair` returns 100. Paying that amount leaves the caller with 0.

## Diagrams

```mermaid
flowchart TD
    A["Pool has 1000 WETH and 100 RDNT"] --> B["Caller asks for 10 LP"]
    B --> C["neededWeth uses the RDNT reserve"]
    C --> D["Quote is 10"]
    D --> E["Fair WETH quote is 100"]
    E --> F["Zap charges 10 and releases 100"]
```

## Impact

The mint is sized off 10 WETH instead of 100 WETH. The caller pays 10 and receives the 100 WETH that 10 LP represents against this pool. Existing LPs are short the 90 WETH difference. The control charges the 100.

## Remediation

Set `neededWeth = (wethReserve * lpAmount) / lpTokenSupply`.

## Fix

**Size neededWeth off the WETH reserve.** `quoteWETH` computes `neededWeth` from `wethReserve`,
the reserve the function already selects for WETH, instead of the RDNT reserve. That one line
(and its comment) is the only change: the storage layout, the interface, `fair`, `quoteFair` and
`zap` are as before.

```diff
         uint256 rdnt = token0 == rdntAddr ? reserve0 : reserve1;
         uint256 lpTokenSupply = totalSupply;
         fair = (wethReserve * lpAmount) / lpTokenSupply;
-        // @> VULN: neededWeth is taken from the RDNT reserve, not the WETH reserve
-        neededWeth = (rdnt * lpAmount) / lpTokenSupply;
+        // FIX: neededWeth is the WETH share of lpAmount, so it uses the WETH reserve
+        neededWeth = (wethReserve * lpAmount) / lpTokenSupply;
         quoted = neededWeth;
     }
```

**Why it stops the exploit.** The attack pays the 10 WETH the buggy quote asks for and receives
the 100 WETH that 10 LP is worth. With the fix the quote for 10 LP is 1000 * 10 / 100 = 100 WETH,
equal to `fair`. The zap tries to pull 100 WETH from a caller holding 10, the transfer reverts with
`bal`, and the whole run is rolled back: the caller gets nothing and the pool keeps its WETH. An
honest zap of 10 LP is charged 100 and released 100.

**Provenance.** Pashov's recommendation for H-01: `neededWeth` should use the `weth` reserve
instead of `rdnt`. The report's sample code also re-derives the amounts from the post-swap
reserves through `router.getAmountIn`, its second point. This PoC has no swap leg and no router
(the zap prices one LP share against fixed reserves), so the patch adopts the reserve correction
only. No fix commit was found: the public
[radiant-capital/v2](https://github.com/radiant-capital/v2/blob/main/contracts/radiant/zap/helpers/UniswapPoolHelper.sol)
repo (last pushed November 2023) still has `neededWeth = (rdnt * lpAmount) / lpTokenSupply`, and
the v2-core repository that holds the review and fix commits is not public.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/31663-h-01-incorrect-quoteweth-implementation-out-of-scope-pashov.sol](patch/src/test/31663-h-01-incorrect-quoteweth-implementation-out-of-scope-pashov.sol);
[test/31663-h-01-incorrect-quoteweth-implementation-out-of-scope-pashov_patch.sol](test/31663-h-01-incorrect-quoteweth-implementation-out-of-scope-pashov_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_quote_charges_10_and_releases_100` (control, original code) | PASS: quoted 10e18, fair 100e18, charged 10e18, released 100e18, caller keeps 100e18 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `bal`; caller gets 0; on the same state the quote is 100e18 and a 10 WETH zap reverts, pool keeps 1000 WETH |
| `test_patched_zapChargesFairQuote` (functionality) | PASS: zap of 10 LP charges 100e18 and releases 100e18, pool unchanged; 1 LP quotes 10e18, 100 LP quotes 1000e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed helper. "Go to the fix" stops on the `neededWeth` line, which now
returns 100 WETH.

## How to reproduce

```bash
cd 31663-h-01-incorrect-quoteweth-implementation-out-of-scope-pashov_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/31663-h-01-incorrect-quoteweth-implementation-out-of-scope-pashov.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Radiant-security-review.md
- Helper: UniswapPoolHelper.quoteWETH in radiant-capital/v2-core
- Synthetic: [test/31663-h-01-incorrect-quoteweth-implementation-out-of-scope-pashov.sol](test/31663-h-01-incorrect-quoteweth-implementation-out-of-scope-pashov.sol)
