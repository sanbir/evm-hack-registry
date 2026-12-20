# GachaTickets — swap quotes the reserves in the wrong order

> **Vulnerability classes:** vuln/logic/price-calculation · vuln/logic/incorrect-order-of-operations

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53301-c-01-incorrect-reserve-order-in-swap-pashov-audit-group-non.md -->
<!-- date: 2025-01 -->

## Key info

| | |
|---|---|
| **Protocol** | GachaTickets |
| **Finding** | Pashov Audit Group C-01, AuditVault 53301 |
| **Vulnerable code** | `GachaTickets.swap` reserve binding |
| **Harm** | Output 90661089388014913158. Fair output 987158034397061298. |
| **Chain** | local synthetic |

## TL;DR

`getReserves` returns `(reserve0, reserve1)` with `token0` the lower address. `_swap` names those words `(wethReserve, tokenReserve)` without checking `token0`. In this pair the ticket is token0, so the payment reserve is 1000 and the ticket reserve is 100, but the quote uses them backwards. `getAmountOut(10, 100, 1000)` pays 90.661 ticket tokens. The sorted quote `getAmountOut(10, 1000, 100)` is 0.987. The control swap sends that fair amount.

## The vulnerable code

```solidity
(uint256 wethReserve, uint256 tokenReserve,) = pair.getReserves();
if (wethReserve == 0 || tokenReserve == 0) revert InvalidPair();
// @> VULN: reserve0 is used as the payment reserve even when token0 is the output token
maxTokens = getAmountOut(cost, wethReserve, tokenReserve);
```

The fix reads `token0` and assigns `wethReserve` from `reserve0` only when `token0` is the payment token.

## Root cause

Uniswap V2 reserve order is address order, not the order of the tokens the caller cares about. Binding `getReserves()` positionally to payment-then-token is correct only when the payment token is token0.

## Preconditions

The ticket token is token0, so `reserve0` is the ticket reserve (100) and `reserve1` is the payment reserve (1000). The swap input is 10 of the payment token. The pair holds the ticket tokens it sends out.

## Attack walkthrough

1. Confirm token0 is the ticket, not the payment token.
2. `swap(10e18)` reads reserves as `(100e18, 1000e18)` and treats the first as payment.
3. The pair transfers `90661089388014913158` ticket tokens to the buyer.
4. The fair constant-product output is `987158034397061298`.
5. `swapSorted` pays that fair amount to the tickets contract.

## Diagrams

```mermaid
flowchart TD
    A["token0 is the ticket"] --> B["getReserves returns ticket then payment"]
    B --> C["VULN: quote treats reserve0 as payment"]
    C --> D["Buyer receives 90.661 tickets"]
    D --> E["Fair output is 0.987 and the sorted swap pays it"]
```

## Impact

The protocol records and transfers 90.661 tickets for a trade whose fair output is 0.987. The extra `89673931353617851860` comes out of the pair. When the inverted quote is used as a minimum instead, the real pool swap reverts and buys are stuck. Sorting by `token0` restores the 0.987 output.

## Remediation

```solidity
uint256 wethReserve = token0 == paymentToken ? reserve0 : reserve1;
uint256 tokenReserve = token0 == paymentToken ? reserve1 : reserve0;
```

## Fix

**Bind Uniswap V2 reserves by `token0` before quoting the swap.** `swap` now reads
`pair.token0()` and assigns `wethReserve` from `reserve0` only when `token0` is the
payment token. Storage layout and the external interface are unchanged. This is the
fix Pashov C-01 recommended
([Gacha security review](https://github.com/pashov/audits/blob/master/team/md/Gacha-security-review_2025-01-27.md)).

```diff
     function swap(uint256 cost) external returns (uint256 maxTokens) {
-        (uint256 wethReserve, uint256 tokenReserve,) = pair.getReserves();
+        address token0 = pair.token0();
+        (uint256 reserve0, uint256 reserve1,) = pair.getReserves();
+        uint256 wethReserve = token0 == paymentToken ? reserve0 : reserve1;
+        uint256 tokenReserve = token0 == paymentToken ? reserve1 : reserve0;
         if (wethReserve == 0 || tokenReserve == 0) revert InvalidPair();
-        // @> VULN: reserve0 is used as the payment reserve even when token0 is the output token
         maxTokens = getAmountOut(cost, wethReserve, tokenReserve);
         pair.sendOut(msg.sender, maxTokens);
     }
```

**Why it stops the exploit.** The pair's `token0` is the ticket, so `getReserves()`
returns `(100e18, 1000e18)`. The patched `swap` maps those words to payment reserve
`1000e18` and ticket reserve `100e18`. `getAmountOut(10e18, 1000e18, 100e18)` returns
`987158034397061298` (0.987 TIX) instead of `90661089388014913158` (90.661 TIX).
The PoC then hits `require(paid == WRONG, "wrong out")` and reverts. The pair still
holds 100 TIX and the buyer still holds 0.

**Provenance.** Pashov C-01 recommends fetching `token0` and mapping
`getReserves()` onto payment/token by address order. The
[PDF report](https://github.com/pashov/audits/blob/master/team/pdf/Gacha-security-review_2025-01-27.pdf)
marks C-01 Resolved at fixes-review commit
`fae67e9381765e7774ad14921579354846b5e444` of `sleekcore/gacha`, but that repository
is not public, so the shipped source could not be inspected. The patch applies the
finding's recommended reserve sort to the PoC `GachaTickets.swap`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/53301-c-01-incorrect-reserve-order-in-swap-pashov-audit-group-non.sol](patch/src/test/53301-c-01-incorrect-reserve-order-in-swap-pashov-audit-group-non.sol);
[test/53301-c-01-incorrect-reserve-order-in-swap-pashov-audit-group-non_patch.sol](test/53301-c-01-incorrect-reserve-order-in-swap-pashov-audit-group-non_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_swapped_reserves_misquote` (control, original code) | PASS: wrong output 90661089388014913158, fair output 987158034397061298, extra 89673931353617851860 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `wrong out`; pair still holds 100 TIX, buyer still holds 0 |
| `test_patched_swapPaysFairOutput` (functionality) | PASS: patched `swap(10e18)` pays 987158034397061298 TIX; `swapSorted` still pays the same fair amount |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `GachaTickets`. "Go to the fix" stops on the `token0` reserve
binding that now quotes 0.987 TIX.

## How to reproduce

```bash
cd 53301-c-01-incorrect-reserve-order-in-swap-pashov-audit-group-non_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/53301-c-01-incorrect-reserve-order-in-swap-pashov-audit-group-non.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Gacha-security-review_2025-01-27.md
