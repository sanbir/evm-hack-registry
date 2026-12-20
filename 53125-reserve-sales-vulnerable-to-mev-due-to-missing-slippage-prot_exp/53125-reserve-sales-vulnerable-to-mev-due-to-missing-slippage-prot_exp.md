# Cork — Reserve sales vulnerable to MEV due to missing slippage protection in `_sellDsReserve`

> **Vulnerability classes:** impact/mev/sandwich · fot-slippage · frontrun-exposure

> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork.
> [output.txt](output.txt) · [test/53125-…_exp.sol](test/53125-reserve-sales-vulnerable-to-mev-due-to-missing-slippage-prot_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53125-reserve-sales-vulnerable-to-mev-due-to-missing-slippage-prot.md -->
<!-- date: 2024-12 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/dex` · `platform/cantina` · `severity/high` · genome: `spot-price` · `sandwich` · `fot-slippage` · `frontrun-exposure`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — protocol DS reserve sales use `amountOutMin = 0`, so MEV can cut LP profits (~36% in the report's e2e) |
| **Protocol** | Cork Protocol — `FlashSwapRouter._sellDsReserve` |
| **Vulnerable code** | `__swapDsforRa(..., amountSellFromReserve, 0, _moduleCore)` |
| **Bug class** | Hardcoded zero min-out on internal reserve sale |
| **Finding** | Cantina — Cork, December 2024 · #53125 · reporter **Sujith Somraaj** |
| **Report** | [cantina_competition_cork_december2024.pdf](https://cdn.cantina.xyz/reports/cantina_competition_cork_december2024.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/53125-reserve-sales-vulnerable-to-mev-due-to-missing-slippage-prot.md) |
| **Fix** | Cork PR 280 — add slippage protection to reserve sales |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. User RA→DS swaps can trigger a protocol reserve sale of DS for RA.
2. `_sellDsReserve` calls the swap with **hardcoded** `amountOutMin = 0`.
3. An MEV bot dumps DS into the pool first; the reserve sale realizes far less RA.
4. LP / protocol profit from the reserve sale drops materially (report: ~36%).

## Diagrams

```mermaid
flowchart LR
  U["User swapRaForDs"] --> R["_sellDsReserve"]
  A["MEV bot"] -->|"dump DS first"| P["AMM"]
  R -->|"swapDsforRa minOut=0"| P
  P -->|"low RA out"| LP["LP profit reduced"]
```

## Impact

Reduced profits for liquidity providers; reserve sales sandwichable; negative pressure on protocol sustainability.

## Sources

- [AuditVault #53125](https://github.com/Auditware/AuditVault/blob/main/findings/53125-reserve-sales-vulnerable-to-mev-due-to-missing-slippage-prot.md)
- [Cantina Cork Dec 2024](https://cdn.cantina.xyz/reports/cantina_competition_cork_december2024.pdf)
- Reduced `_sellDsReserve` path from the finding (Cork PR 280 fixed)

## Fix

**Bound the DS reserve sale by a recorded-pool minOut instead of 0.** `_sellDsReserve` now quotes `amountOutMin` from the AMM reserves recorded at `fundReserve`. `swapRaForDs` keeps its signature. `refReserveRa` and `refReserveDs` are appended after the existing state.

```diff
     uint256 public lastReserveSaleProfit;
+    uint256 public refReserveRa;
+    uint256 public refReserveDs;
...
         dsReserve += amount;
+        if (refReserveDs == 0) {
+            refReserveRa = amm.reserveRa();
+            refReserveDs = amm.reserveDs();
+        }
...
         dsReserve -= amountSellFromReserve;
-        uint256 profitRa = _swapDsforRa(amountSellFromReserve, 0);
+        require(refReserveDs != 0, "no reference pool");
+        uint256 minOut = (refReserveRa * amountSellFromReserve) / (refReserveDs + amountSellFromReserve);
+        uint256 profitRa = _swapDsforRa(amountSellFromReserve, minOut);
         lastReserveSaleProfit = profitRa;
         lpProfitRa += profitRa;
+        refReserveRa = amm.reserveRa();
+        refReserveDs = amm.reserveDs();
```

**Why it stops the exploit.** The dump moves the 100/100 pool so a 10 DS reserve sale would return 4.761904761904761904 RA. The floor from the recorded 100/100 pool is 9.090909090909090909 RA. `swapDsForRa` reverts with `InsufficientOutputAmount`, `run()` reverts with it, the dump rolls back, `lpProfitRa` stays 0, the router keeps its 10 DS, and the attacker holds 0 RA. An honest sale with no dump still pays the 9.090909090909090909 RA quote.

**Provenance.** Cantina recommended adding slippage protection to reserve sales ([report](https://cdn.cantina.xyz/reports/cantina_competition_cork_december2024.pdf)). The report marks the issue Fixed in [PR 280](https://github.com/Cork-Technology/Depeg-swap/pull/280). User-facing `amountOutMin` on `swapRaforDs` / `swapDsforRa` already existed before that PR. PR 280 added CT/DS/PA minima on `redeemEarly` and bound the DS permit to the caller; `_sellDsReserve` at merge commit `11609f3` and on current `main` still passes `amountOutMin` 0. The earlier Sherlock duplicate ([issue 97](https://github.com/sherlock-audit/2024-08-cork-protocol-judging/issues/97)) was closed Won't Fix; Cork noted that a minOut quoted from the live pool after a market shift does not help. This reduction has no oracle, so the patch records the pool at `fundReserve` and uses that quote as the floor. A live spot quote at sale time would match the already-dumped output and would not stop this run. The Key info row that says Cork PR 280 added slippage protection to reserve sales does not match the shipped `_sellDsReserve`.

**Verified with Foundry.** The patched copy is [patch/src/test/53125-reserve-sales-vulnerable-to-mev-due-to-missing-slippage-prot.sol](patch/src/test/53125-reserve-sales-vulnerable-to-mev-due-to-missing-slippage-prot.sol). [test/53125-reserve-sales-vulnerable-to-mev-due-to-missing-slippage-prot_patch.sol](test/53125-reserve-sales-vulnerable-to-mev-due-to-missing-slippage-prot_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: dump then reserve sale; the PoC requires LP profit to fall below 80% of the pre-dump quote |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `InsufficientOutputAmount`; reserve stays 10 DS, `lpProfitRa` stays 0, attacker RA stays 0, pool stays 100/100 |
| `test_patched_honestReserveSalePaysFairRa` (honest sale) | PASS: with no dump the sale pays 9.090909090909090909 RA and the user receives 1 DS |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the reserve sale that now passes the 9.09 RA floor and reverts.
