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

**Bound the DS reserve sale by an earlier-block reference pool, less 10%, instead of 0.** `_sellDsReserve` now passes `amountOutMin` = the RA the sale would fetch at a reference pool, less `MAX_RESERVE_SLIPPAGE_BPS` (10%). The first router call in each block records the pool, and that observation becomes the reference only in a later block. `swapRaForDs` and `fundReserve` keep their signatures; `refReserveRa`, `refReserveDs`, `obsReserveRa`, `obsReserveDs` and `obsBlock` are appended after the existing state.

```diff
     uint256 public lastReserveSaleProfit;
+    uint256 public refReserveRa;
+    uint256 public refReserveDs;
+    uint256 public obsReserveRa;
+    uint256 public obsReserveDs;
+    uint256 public obsBlock;
 
+    uint256 public constant MAX_RESERVE_SLIPPAGE_BPS = 1_000;
+
...
     function fundReserve(uint256 amount) external {
+        _syncReference();
         ds.transferFrom(msg.sender, address(this), amount);
         dsReserve += amount;
+        if (refReserveDs == 0 && amount > 0) {
+            refReserveRa = amm.reserveRa();
+            refReserveDs = amm.reserveDs();
+        }
     }
...
     function swapRaForDs(uint256 raIn, uint256 amountSellFromReserve) external returns (uint256 dsOut) {
+        _syncReference();
         ra.transferFrom(msg.sender, address(this), raIn);
...
-    /// @dev VERBATIM bug: reserve sale with amountOutMin = 0.
+    /// @dev Reserve sale bounded by the reference pool minus MAX_RESERVE_SLIPPAGE_BPS.
     function _sellDsReserve(uint256 amountSellFromReserve) internal {
         dsReserve -= amountSellFromReserve;
-        // FIX: pass a real minOut (spot/oracle-bounded) instead of 0.
-        uint256 profitRa = _swapDsforRa(amountSellFromReserve, 0); // @> VULN: amountOutMin hardcoded to 0
+        uint256 refOut = (refReserveRa * amountSellFromReserve) / (refReserveDs + amountSellFromReserve);
+        uint256 minOut = (refOut * (10_000 - MAX_RESERVE_SLIPPAGE_BPS)) / 10_000;
+        uint256 profitRa = _swapDsforRa(amountSellFromReserve, minOut);
         lastReserveSaleProfit = profitRa;
         lpProfitRa += profitRa;
+        // Move the reference and the pending observation by this sale only, so a
+        // second reserve sale is bounded against the pool this one left behind.
+        refReserveRa -= refOut;
+        refReserveDs += amountSellFromReserve;
+        obsReserveRa -= (obsReserveRa * amountSellFromReserve) / (obsReserveDs + amountSellFromReserve);
+        obsReserveDs += amountSellFromReserve;
     }
 
+    /// @dev The reference only takes an observation made in an earlier block, so a
+    ///      dump in the same block as the sale cannot lower the floor.
+    function _syncReference() internal {
+        if (block.number == obsBlock) return;
+        if (obsReserveDs != 0) {
+            refReserveRa = obsReserveRa;
+            refReserveDs = obsReserveDs;
+        }
+        obsReserveRa = amm.reserveRa();
+        obsReserveDs = amm.reserveDs();
+        obsBlock = block.number;
+    }
```

**Why it stops the exploit.** The reference is the 100/100 pool observed before the dump. There 10 DS fetches 9.090909090909090909 RA, so the floor is 8.181818181818181818 RA. The dump moves the live pool so the sale would return 4.761904761904761904 RA. `swapDsForRa` reverts with `InsufficientOutputAmount`, `run()` reverts with it, the dump rolls back, `lpProfitRa` stays 0, the router keeps its 10 DS, and the attacker holds 0 RA. The same sandwich in a later block also reverts, because the dump lands after that block's observation. Ordinary trades still work: after third-party sales of 0.01 DS and 1 DS, a 5 DS reserve sale pays 4.669375483449627398 RA and a second one in the same block pays 4.248748919766209021 RA.

**Provenance.** Cantina recommended adding slippage protection to reserve sales ([report](https://cdn.cantina.xyz/reports/cantina_competition_cork_december2024.pdf)). The report marks the issue Fixed in [PR 280](https://github.com/Cork-Technology/Depeg-swap/pull/280). User-facing `amountOutMin` on `swapRaforDs` / `swapDsforRa` already existed before that PR. PR 280 added CT/DS/PA minima on `redeemEarly` and bound the DS permit to the caller; `_sellDsReserve` at merge commit `11609f3` and on current `main` still passes `amountOutMin` 0. The earlier Sherlock duplicate ([issue 97](https://github.com/sherlock-audit/2024-08-cork-protocol-judging/issues/97)) was closed Won't Fix; Cork noted that a minOut quoted from the live pool after a market shift does not help, and the judge pointed to a TWAP or an external oracle. This reduction has no oracle, so the patch is our own minimal reading of the recommendation: a block-delayed reference with a 10% tolerance. A live spot quote at sale time would match the already-dumped output and would not stop this run. Limits: a dump held across a block boundary can move the reference, as with any short TWAP. A reserve-sale buy that reverts records nothing, so after a lasting move above 10% the reference catches up through the next non-reverting router call (`fundReserve`, or a buy without a reserve sale) one block later. The first reference is the pool at the first `fundReserve` with a non-zero amount. The Key info row that says Cork PR 280 added slippage protection to reserve sales does not match the shipped `_sellDsReserve`.

**Verified with Foundry.** The patched copy is [patch/src/test/53125-reserve-sales-vulnerable-to-mev-due-to-missing-slippage-prot.sol](patch/src/test/53125-reserve-sales-vulnerable-to-mev-due-to-missing-slippage-prot.sol). [test/53125-reserve-sales-vulnerable-to-mev-due-to-missing-slippage-prot_patch.sol](test/53125-reserve-sales-vulnerable-to-mev-due-to-missing-slippage-prot_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: dump then reserve sale; the PoC requires LP profit to fall below 80% of the pre-dump quote |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `InsufficientOutputAmount` against the 8.18 RA floor; reserve stays 10 DS, `lpProfitRa` stays 0, attacker RA stays 0, pool stays 100/100 |
| `test_patched_exploitBlockedInLaterBlock` (same sandwich one block after funding) | PASS: the reserve-sale buy reverts with `InsufficientOutputAmount`; reserve stays 10 DS, `lpProfitRa` stays 0 |
| `test_patched_honestReserveSalePaysFairRa` (honest sale) | PASS: with no dump the sale pays 9.090909090909090909 RA and the user receives 1 DS |
| `test_patched_saleAfterOrdinaryTradeStillWorks` (ordinary trades first) | PASS: after 0.01 DS and 1 DS of third-party sales, two 5 DS reserve sales in one block pay 4.669375483449627398 and 4.248748919766209021 RA |
| `test_patched_referenceFollowsLastingPriceMove` (30 DS lasting move) | PASS: the sale reverts in the block of the move; after a buy without a reserve sale in the next block, the sale a block later pays 5.494505494505494505 RA |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the reserve sale that now carries the 8.18 RA floor and reverts.
