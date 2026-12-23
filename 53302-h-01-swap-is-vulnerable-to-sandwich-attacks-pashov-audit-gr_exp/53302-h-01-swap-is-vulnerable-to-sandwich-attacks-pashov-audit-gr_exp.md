# Gacha `_swap` sets its own slippage floor from the spot price

> **Vulnerability classes:** vuln/defi/sandwich-attack · vuln/defi/slippage

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53302-h-01-swap-is-vulnerable-to-sandwich-attacks-pashov-audit-gr.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Buyer receives 41,591 MEME, which is 44,536 below the 86,127 stated minimum. Searcher keeps 54,273 PAY |
| **Vulnerable contract** | `GachaTickets._swap` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Slippage floor computed from the in-transaction spot quote |

## TL;DR

`GachaTickets._swap` sets `minTokens` to 95% of `getAmountOut` on the reserves it just read. A searcher can move that price in the same transaction, before the ticket swap. The buyer's fill is 41,591 MEME. The minimum implied by the pre-trade quote is 86,127 MEME, so the buyer is short 44,536 MEME, and the searcher keeps 54,273 PAY. The fixed purchase takes that 86,127 as `minOut`: the same price move reverts, and the unmoved pool pays 90,661 MEME.

## Background

Pashov Audit Group reviewed Gacha on 2025-01-27 (H-01, high). Buying a ticket swaps a payment token for a meme token through Uniswap V2. The report's `_swap` reads `getReserves`, quotes `getAmountOut`, and passes 95% of that quote as `amountOutMin`. The synthetic keeps payment as pair token0 so that reserve read matches the quoted code. A separate reserve-order bug in the same review is not this finding.

## The vulnerable code

```solidity
uint256 maxTokens = uni.getAmountOut(cost, wethReserve, tokenReserve); // includes 0.3%
// @> VULN: minTokens is 95% of this transaction's spot quote, so a same-tx price move sets the floor
uint256 minTokens = Math.mulDiv(maxTokens, 95, 100); // 5% slippage
```

The recommended fix passes the buyer's minimum in from the frontend:

```diff
-        uint256 minTokens = Math.mulDiv(maxTokens, 95, 100); // 5% slippage
-        uni.swapExactTokensForTokens(cost, minTokens, path, address(this), block.timestamp + 1);
+        // minOut is the buyer-supplied frontend minimum
+        uni.swapExactTokensForTokens(cost, minOut, path, address(this), block.timestamp + 1);
```

## Root cause

The floor is a function of the reserves at the moment `_swap` runs. Those reserves are public pool state. Nothing in the function binds the floor to a quote the buyer signed before the searcher's trade. The 5% band only limits slippage against the already-moved price.

## Preconditions

- The pool has 1,000,000 PAY and 1,000,000 MEME. A 100,000 PAY swap quotes 90,661 MEME. 95% of that quote is 86,127 MEME.
- The ticket contract holds the 100,000 PAY cost and will swap it for the meme token with no caller-supplied minimum.
- The searcher can trade the same pair in the same transaction, before and after the ticket swap.

## Attack walkthrough

1. The fair quote for 100,000 PAY is 90,661 MEME. The stated minimum is 86,127.
2. The searcher swaps 500,000 PAY for MEME. The pair stores the new reserves.
3. The buyer calls `purchase`. `_swap` reads those reserves.
4. `getAmountOut` on the moved reserves is the new spot quote. `minTokens` is 95% of that quote.
5. `swapExactTokensForTokens` is called with that `minTokens`. The buyer receives 41,591 MEME.
6. 41,591 is at least the moved floor, and 44,536 below 86,127.
7. The searcher sells the MEME back and is paid 54,273 PAY.

## Diagrams

```mermaid
flowchart TD
    A["Fair quote for 100000 PAY is 90661 MEME"] --> B["Stated minimum is 95 percent, 86127 MEME"]
    B --> C["Searcher buys MEME and the pair stores the new reserves"]
    C --> D["Gacha reads those reserves and sets minTokens to 95 percent of the new quote"]
    D --> E["The ticket swap clears the moved floor"]
    E --> F["Buyer receives 41591 MEME, 44536 under 86127"]
    F --> G["Searcher sells MEME and keeps 54273 PAY"]
```

## Impact

The ticket buyer is filled 41,591 MEME instead of at least 86,127. The gap is 44,536 MEME. The searcher's round trip extracts 54,273 PAY from the same reserves. On the fixed path, `purchase(86127)` reverts after that price move and the cost stays in the contract, while the same call on the unmoved pool pays 90,661 MEME.

## PoC

```bash
cd 53302-h-01-swap-is-vulnerable-to-sandwich-attacks-pashov-audit-gr_exp
forge test -vv
```

`test_exploit_user_receives_less_than_stated_min` asserts the stated minimum is 86,127, the buyer receives 41,591, the shortfall is 44,536, and the searcher is paid 54,273 PAY. `test_control_stated_min_reverts_after_the_same_price_move` asserts `purchase(86127)` reverts `INSUFFICIENT_OUTPUT` and the 100,000 PAY cost stays put. `test_control_stated_min_pays_the_fair_quote` asserts the unmoved pool pays 90,661 MEME, which is above 86,127.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/53302-h-01-swap-is-vulnerable-to-sandwich-attacks-pashov-audit-gr.md
- Pashov report (Gacha, 2025-01-27): https://github.com/pashov/audits/blob/master/team/md/Gacha-security-review_2025-01-27.md
- Quoted source: `GachaTickets._swap` as printed in that report. The client repository is not linked from the report; this file is the reduced synthetic.

## Fix

**Pass the buyer's minimum out into purchase instead of 95% of the spot quote.** `purchase` gains a `minOut` argument and `_swap` uses that value as `swapExactTokensForTokens`'s floor; it no longer sets `minTokens` to 95% of `getAmountOut` on the reserves read in the same call. Storage layout is unchanged (`lastMin` still records the floor that was used). `GachaFixed` in the same file is left as the original control.

```diff
-    function purchase() external returns (uint256 actualTokens) {
-        actualTokens = _swap(memeToken, cost);
+    function purchase(uint256 minOut) external returns (uint256 actualTokens) {
+        actualTokens = _swap(memeToken, cost, minOut);
         lastActual = actualTokens;
         IERC20(memeToken).transfer(msg.sender, actualTokens);
     }

-    function _swap(address token, uint256 cost_) private returns (uint256 actualTokens) {
+    function _swap(address token, uint256 cost_, uint256 minOut) private returns (uint256 actualTokens) {
         ...
-        uint256 maxTokens = uni.getAmountOut(cost_, wethReserve, tokenReserve); // includes 0.3%
-        // @> VULN: minTokens is 95% of this transaction's spot quote, so a same-tx price move sets the floor
-        uint256 minTokens = Math.mulDiv(maxTokens, 95, 100); // 5% slippage
+        // FIX: minOut is the buyer-supplied frontend minimum, not 95% of this transaction's spot quote
+        uint256 minTokens = minOut;
         lastMin = minTokens;
```

The PoC's helper contracts are adapted to the new entry point: the buyer forwards a minimum, and the exploit passes the one it quoted before the front-run.

```diff
 contract Victim {
-    function buy(GachaTickets gacha) external returns (uint256) {
-        return gacha.purchase();
+    function buy(GachaTickets gacha, uint256 minOut) external returns (uint256) {
+        return gacha.purchase(minOut);
     }
 }
 ...
-        uint256 got = victim.buy(gacha);
+        uint256 got = victim.buy(gacha, statedMin);
```

**Why it stops the exploit.** The sandwich works because `_swap` reads the reserves the front-run just moved and sets the floor from that quote: after 500,000 PAY goes in, the buyer is filled 41,591 MEME against a stated minimum of 86,127. With the fix the floor is a MEME amount chosen before the transaction. Quoted on the 1,000,000/1,000,000 pool it is 86,127, so `purchase(86127)` after that same price move reverts with `INSUFFICIENT_OUTPUT` and the 100,000 PAY cost stays in the contract. The PoC's own run does exactly this: `Victim.buy` passes 86,127 as `minOut` right after the front-run, the router reverts with `INSUFFICIENT_OUTPUT`, and the front-run swap is rolled back with it (buyer 0 MEME, pool back at 1,000,000/1,000,000, searcher profit 0).

**Provenance.** Pashov Audit Group's [Gacha review](https://github.com/pashov/audits/blob/master/team/md/Gacha-security-review_2025-01-27.md) (H-01) recommends calculating `minTokens` on the frontend and passing it as an input parameter to `GachaTickets.purchase()`. The report lists a fixes review commit (`fae67e93` in `sleekcore/gacha`), but that repository is not public, so the shipped change could not be checked. The patch implements the recommendation. Because the fix changes `purchase`'s signature, the patched copy of the PoC also changes its helpers: `Victim.buy` takes the buyer's minimum and forwards it, and `Exploit.run` passes `statedMin`, the 95% quote it computed on the fair pool before the front-run. The searcher's own steps are unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/53302-h-01-swap-is-vulnerable-to-sandwich-attacks-pashov-audit-gr.sol](patch/src/test/53302-h-01-swap-is-vulnerable-to-sandwich-attacks-pashov-audit-gr.sol); [test/53302-h-01-swap-is-vulnerable-to-sandwich-attacks-pashov-audit-gr_patch.sol](test/53302-h-01-swap-is-vulnerable-to-sandwich-attacks-pashov-audit-gr_patch.sol) runs the same `Exploit` against it, and the real-world order (floor quoted, then front-run, then purchase).

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_user_receives_less_than_stated_min` (control, original code) | PASS: buyer receives 41,591 MEME, 44,536 under 86,127; searcher keeps 54,273 PAY |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `INSUFFICIENT_OUTPUT`; buyer holds 0 MEME, GachaTickets keeps 100,000 PAY, pool stays 1,000,000/1,000,000, profit 0 |
| `test_patched_sandwichedPurchaseRevertsOnMinOut` (floor quoted before a 500,000 PAY front-run) | PASS: `purchase(86127)` reverts with `INSUFFICIENT_OUTPUT` instead of filling 41,591 MEME |
| `test_patched_purchaseAtFairPriceStillWorks` (functionality) | PASS: an unmanipulated `purchase(86127)` receives 90,661 MEME |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed GachaTickets. "Go to the fix" stops in `GachaTickets.purchase`, where the buyer's `minOut` (86,127 MEME) is passed into `_swap` as the floor; the router then rejects the 41,591 MEME fill with `INSUFFICIENT_OUTPUT`.
