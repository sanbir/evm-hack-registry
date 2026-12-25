# SOLAURUM — the token burns its own pair reserve after every sale through a public sell helper

> **Vulnerability classes:** vuln/defi/reserve-manipulation · vuln/logic/pool-reserve-burn · vuln/access-control/unprotected-sell-helper
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks BNB Chain at block 139,480,298 and `[PASS] testExploit` plus `[PASS] testControl_SingleRoundTripNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **486.879320979704544162 SOL** (BEP-20 SOL) drained from the SOU/SOL pair — its whole SOL reserve. The attacker kept **455.869510619154324920 SOL + 47.617919208101164266 USDT**; the rest covered flash-loan fees. The seedless Playground nets the same 455.846177 SOL. |
| **Vulnerable contract** | SOLAURUM / SOU token (contract name `TIPToken`) [`0xFF1abf9B7302E7F5A56C97E94335F544F5200Ae9`](https://bscscan.com/address/0xff1abf9b7302e7f5a56c97e94335f544f5200ae9#code) |
| **Sell helper** | public `sellTIP(uint256)` driver (unverified) [`0xCB3c6c789f905370cc6ee7D6FCa3600239d06FE5`](https://bscscan.com/address/0xcb3c6c789f905370cc6ee7d6fca3600239d06fe5) |
| **Victim** | SOU/SOL PancakeSwap pair [`0x1f4496498bc9D81740233B1A5D55d5bEe1516B72`](https://bscscan.com/address/0x1f4496498bc9d81740233b1a5d55d5bee1516b72) (its LP holders) |
| **Attack tx** | [`0x76a23482f33377b58703e5adc3a717f06431758f0a91069047b69145a3ccef54`](https://bscscan.com/tx/0x76a23482f33377b58703e5adc3a717f06431758f0a91069047b69145a3ccef54) |
| **Chain / block / date** | BNB Chain / fork block **139,480,298** (one block before the attack tx) / 2026-12-15 |

## TL;DR

SOU's verified source carries a `burnFromPool(amount)` function that moves SOU from the SOU/SOL pair to the dead address and syncs the pair. It is `onlyMining`, but the mining-side sell helper (`0xcb3c6c78…`) exposes `sellTIP(uint256)` to anyone and, on **every** sale, sells the caller's SOU into the pair for SOL and then calls `burnFromPool()` for about 94% of what it just sold. So each sale pays the seller SOL out of the pair while the pair's SOU reserve is restored by the burn — the SOU reserve barely moves while its SOL reserve drops. There is no rate limit on how often this reserve burn can fire, so an attacker can run it dozens of times in a single transaction.

The attacker gathers 26,000 SOL of working capital (a Venus loan plus four PancakeSwap V3 flash loans and one V2 flash-swap), buys almost all of the pair's SOU, and then alternates small `sellTIP()` sells with buy-backs. Each round keeps the attacker's SOL roughly constant while cutting the pair's SOU reserve ~15%; after about 60 rounds the SOU held dwarfs the pair's remaining reserve, and selling it empties the pair's SOL. Everything is repaid in reverse order.

Reproduction: one flash-loaned run drains the pair's **486.88 SOL**, leaving ~0.02 SOL, and keeps **455.85 SOL** after fees. A benign single buy-and-sell round trip through the same helper, with no repeated drain loop, only pays swap and token fees and **loses 47.95 SOL** — so the repeated `sellTIP()`/`burnFromPool()` reserve burn is the entire source of the gain.

## The call

```solidity
// SOU (TIPToken). onlyMining, but the public sell helper is "mining" and calls this after every sale.
function burnFromPool(uint256 amount) external onlyMining {
    require(pool != address(0), "Pool not set");
    require(balanceOf(pool) >= amount, "Pool balance insufficient");

    _transfer(pool, address(0xdead), amount); // @> burns SOU out of the pair, with no cooldown
    _syncPool();                              // pushes the burn into the pair's reserves

    emit BurnedFromPool(amount);
}
```

`sellTIP()` sells ~94% of the caller's SOU into the pair (the pair pays out SOL) and then burns ~94% of that same SOU back out of the pair. Net per sale: the pair's SOU reserve is roughly unchanged while its SOL reserve falls. Because nothing caps how many times `burnFromPool()` can fire, the attacker compounds that imbalance across many sells in one transaction until the pair's SOL is gone.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant F as FlashLoans
    participant H as SellHelper
    participant O as SOU
    participant P as Pair
    A->>F: borrow 26000 SOL
    A->>P: buy almost all the SOU
    loop 60 rounds
        A->>H: sellTIP a little SOU
        H->>P: sell SOU for SOL to attacker
        H->>O: burnFromPool 94 percent of it
        O->>P: move that SOU to dead and sync
        A->>P: buy the SOU back with the SOL
    end
    A->>P: dump the held SOU for the pair SOL
    A->>F: repay all loans
```

## Fix

**Rate-limit the pool-reserve burn so it cannot be compounded inside one transaction.** The reserve
burn is meant to recycle a small slice of the pair's SOU over time, not to be fired dozens of times
in a single block. Gate `burnFromPool()` to at most one burn per block with a stored block marker.
The attacker's first `sellTIP()` still lands its burn, but every later `sellTIP()` in the same
transaction now reverts inside `burnFromPool()`, which reverts the whole drain loop. Only a single
small burn can happen per block, so the pair's SOU reserve barely moves and the sell-back gets
essentially the market rate — the round trip then nets a loss, exactly like the negative-control
test. The intended once-per-period recycling is preserved.

```diff
+    uint256 public lastPoolBurnBlock;
+
     function burnFromPool(uint256 amount) external onlyMining {
         require(pool != address(0), "Pool not set");
+        require(block.number > lastPoolBurnBlock, "Pool burn: once per block");
+        lastPoolBurnBlock = block.number;
         require(balanceOf(pool) >= amount, "Pool balance insufficient");

         _transfer(pool, address(0xdead), amount);
         _syncPool();

         emit BurnedFromPool(amount);
     }
```

**Why it stops the exploit.** The drain needs ~60 reserve burns in one transaction to move the pair's
SOU reserve far enough that the final sells can take its SOL. With the guard, the second
`sellTIP()` of the loop calls `burnFromPool()` in the same block, hits `require(block.number >
lastPoolBurnBlock)`, and reverts, so the attacker's whole transaction reverts and nothing is drained.
A more thorough fix also removes the standing public `sellTIP()` reserve burn on the (unverified)
mining helper, or caps the burn to a fraction of the reserve per real time window; the one-point
guard above is the smallest change that neutralizes the in-transaction compounding.

> **Provenance.** The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2132856291983040822).
> SOU's verified source (contract name `TIPToken`, the same family as the `TIPMine` token exploited on
> 2026-10-17) already carries `[FIX V1]`–`[FIX V7]` notes and still ships `burnFromPool()`. The sell helper
> that drives it is unverified, and no fixed redeploy was found, so the Solidity above is the recommended
> patch, not something the project is known to have shipped. The on-chain contract is compiled with solc
> 0.8.34 via-IR, so an etched runtime patch is not included here — the diff above is the fix of record.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-SOLAURUM_exp -vv
```

`testExploit` asserts the attacker nets +455.869510619154324920 SOL and +47.617919208101164266 USDT
(within 0.1 SOL, since the PoC sizes its own trades) and that the pair's SOL reserve is drained to
near zero. `testControl_SingleRoundTripNoProfit` runs the same buy-and-sell round trip through the
helper once, without the repeated drain loop, and asserts it loses money — isolating the repeated
`sellTIP()`/`burnFromPool()` reserve burn as the sole source of profit.
