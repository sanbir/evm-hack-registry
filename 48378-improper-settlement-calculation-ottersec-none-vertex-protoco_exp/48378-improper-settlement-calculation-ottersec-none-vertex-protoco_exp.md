# Vertex PerpEngine — settlement pays the whole AMM instead of the LP share

> **Vulnerability classes:** vuln/logic/price-calculation · vuln/logic/wrong-condition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/48378-improper-settlement-calculation-ottersec-none-vertex-protoco.md -->
<!-- date: 2024-01 -->

## Key info

| | |
|---|---|
| **Protocol** | Vertex PerpEngine |
| **Finding** | OtterSec, Shiva Shankar, AuditVault 48378 |
| **Vulnerable code** | `PerpEngine.settle` position PnL |
| **Harm** | Paid 200 quote. The trader's 10 percent LP share is fairly 20. Extra 180. |
| **Chain** | local synthetic |

## TL;DR

`getSettlementState` adds the AMM's entire base and quote into the trader's PnL. Only `amountLp / supply` of that inventory belongs to the trader. With price 1, 100 base, 100 quote, and a 10 of 100 LP position, settlement pays 200 quote. The fair figure is 20. A second engine that scales by the LP share pays 20.

## The vulnerable code

```solidity
// @> VULN: adds the entire AMM base and quote, not amountLp/supply of the pool
positionPnlX18 = priceX18.mul(balance.amountX18 + ammBaseX18) + balance.vQuoteBalanceX18 + ammQuoteX18;
```

The fix multiplies `ammBaseX18` and `ammQuoteX18` by `amountLp / supply` before adding them.

## Root cause

The settlement formula treats pool inventory as if the settler owned all of it. Every LP who settles is credited with the same full pool value, so the quote vault can be drained down to the last settler's full-pool claim.

## Preconditions

The trader has a non-zero LP balance that is less than the total supply, and the AMM holds base and quote. No oracle update is required. Price is 1.0 in this run so the quote units are the raw inventory.

## Attack walkthrough

1. The trader deposits 10 LP against a supply of 100. Position base and vQuote are 0.
2. The pool holds 100 base and 100 quote.
3. `settle` at price 1 computes `1 * (0 + 100) + 0 + 100 = 200` and transfers 200 quote.
4. The fair PnL is `1 * (0 + 10) + 10 = 20`.
5. The control engine pays 20.

## Diagrams

```mermaid
flowchart TD
    A["Trader owns 10 of 100 LP"] --> B["Pool holds 100 base and 100 quote"]
    B --> C["VULN: PnL adds the whole pool"]
    C --> D["Settlement pays 200 quote"]
    D --> E["Fair share is 20 and the control pays 20"]
```

## Impact

The settler receives 200 quote instead of 20. The extra 180 is other LPs' inventory. Repeating the settle for every LP would credit the full pool once per LP.

## Remediation

Scale `ammBase` and `ammQuote` by `amountLp / supply` before adding them to the position PnL.

## Fix

**Credit only the LP's amountLp/supply share of the AMM in settlement PnL.** `settle` now
multiplies `ammBaseX18` and `ammQuoteX18` by `amountLp / supply` before adding them to the
position PnL. That is the only change: the storage layout, the interface and the rest of the
engine are as before. Vertex's published `PerpEngine.calculatePositionPnl`
([vertex-contracts](https://github.com/vertex-protocol/vertex-contracts/blob/f910dc6c9c37487cf4d7c0dbb7cd09823a2fd51c/core/contracts/PerpEngine.sol#L155-L180))
does the same scaling.

```diff
     function settle(address trader, int256 priceX18) external returns (int256 positionPnlX18) {
         Balance memory balance = balances[trader];
-        // @> VULN: adds the entire AMM base and quote, not amountLp/supply of the pool
-        positionPnlX18 = priceX18.mul(balance.amountX18 + ammBaseX18) + balance.vQuoteBalanceX18 + ammQuoteX18;
+        // FIX: credit only this LP's amountLp/supply share of the AMM base and quote
+        positionPnlX18 = priceX18.mul(balance.amountX18 + ammBaseX18 * balance.amountLp / supply) + balance.vQuoteBalanceX18 + ammQuoteX18 * balance.amountLp / supply;
         require(positionPnlX18 > 0, "pnl");
         quoteToken.transfer(trader, uint256(positionPnlX18));
     }
```

**Why it stops the exploit.** The harm is the PnL that adds the whole pool: 100 base and
100 quote credited to a trader who owns 10 of 100 LP, paid out as 200 quote. With the fix the
AMM terms are 10 base and 10 quote, so `settle` at price 1 pays `1 * (0 + 10) + 0 + 10 = 20`
quote. The run's check that it was paid the whole-pool 200 (`require(paid == 200e18)`) reverts
with `paid`, the run is rolled back and the engine keeps its 200 quote. Settling the same
position on its own pays 20 and leaves 180 for the other LPs.

**Provenance.** OtterSec recommends using the `amountLp/supply` ratio of the pool; the finding
says the fix shipped as Vertex patch #130, which is not public. Vertex's published
`calculatePositionPnl` adds `ammBase.mul(lpBalance.amount).div(lpState.supply)` and
`ammQuote.mul(lpBalance.amount).div(lpState.supply)`. The patch applies that scaling to the
PoC's one-line formula with plain integer `* amountLp / supply`, because the PoC's `MathHelper`
has no `div`; for these X18 values the result is the same. Vertex's separate
`lpBalance.amount == 0` branch is not needed here: a zero LP balance already scales the AMM
terms to 0.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/48378-improper-settlement-calculation-ottersec-none-vertex-protoco.sol](patch/src/test/48378-improper-settlement-calculation-ottersec-none-vertex-protoco.sol);
[test/48378-improper-settlement-calculation-ottersec-none-vertex-protoco_patch.sol](test/48378-improper-settlement-calculation-ottersec-none-vertex-protoco_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_settlement_pays_the_whole_pool` (control, original code) | PASS: paid 200e18, fair 20e18, extra 180e18 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `paid`; engine keeps 200 quote, trader gets 0; the same settle alone pays 20e18 and leaves 180e18 |
| `test_patched_settlementPaysEachLpShare` (functionality) | PASS: LPs with 10 and 90 of 100 are paid 20 and 180, exactly the pool's 200; at price 2 a 10% LP is paid 30; no LP balance reverts with `pnl` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed engine. "Go to the fix" stops on the PnL line that now scales the AMM
terms by `amountLp / supply`.

## How to reproduce

```bash
cd 48378-improper-settlement-calculation-ottersec-none-vertex-protoco_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/48378-improper-settlement-calculation-ottersec-none-vertex-protoco.md
- Vertex: https://vertexprotocol.io/
- The finding says the PnL was changed to the `amountLp/supply` ratio in patch #130.
