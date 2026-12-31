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

**Stop sales from burning SOU out of the pair's reserve.** `burnFromPool()` now burns only for the mining burn: when the caller is the mining contract, the admin contract or the owner. A burn requested by any other `authorized` contract returns without burning. The public sell helper is such a contract and calls `burnFromPool()` after every sale, so a sale becomes a plain AMM sale: the SOU that was sold stays in the pair. One line of code is added. Nothing else changes: no storage, interface or constructor change, and a seller is paid the same SOL as before.

```diff
     function burnFromPool(uint256 amount) external onlyMining {
         require(pool != address(0), "Pool not set");
+        // [FIX] only the scheduled mining burn (mining contract, admin contract, owner) takes SOU out of the pair.
+        // A burn requested by any other authorized contract (the public sell helper, after every sale) is skipped.
+        if (msg.sender != miningContract && msg.sender != adminContract && msg.sender != owner()) return;
         require(balanceOf(pool) >= amount, "Pool balance insufficient");
         
         _transfer(pool, address(0xdead), amount);
```

**Why it stops the exploit.** The drain works because every `sellTIP()` ends with a burn out of the pair: a sale and a buy-back then leave the pair with the same SOL and about 15% less SOU, and 60 such rounds make the attacker's SOU dwarf the pair's reserve. With the fix, round 1 sells 260,787,521.86 SOU for 4,182.70 SOL and the helper's `burnFromPool(245,140,270.55 SOU)` returns without burning. The buy-back with those 4,182.70 SOL then puts the pair back at 26,486.88 SOL with 1,388,264,755.03 SOU, slightly more than the 1,387,167,669.46 it held before the round, and the exploit keeps only 4% of the SOU it bought back. The reserve never shrinks, so in round 11 the exploit holds 275,672,590.83 SOU and tries to sell 279,635,530.51: the helper's `transferFrom` reverts with `ERC20InsufficientBalance` and the whole transaction is rolled back. The attacker gets nothing and the pair keeps its 486.879320979704544162 SOL.

**Provenance.** The fix is derived; it is not something the project is known to have shipped. No post-mortem, fix commit or patched redeploy was found (web searches for SOLAURUM / SOU, the token address, `TIPToken` and `sellTIP` / `burnFromPool` returned nothing on this incident; the alert by [@_sikk718](https://x.com/_sikk718/status/2132856291983040822) needs a login and was not read). The sell helper that makes the call is unverified and cannot be patched here, so the patch is in the verified token, in the function that does the burn. Three choices behind it:

- The helper's call is skipped, not rejected. The helper propagates a revert of `burnFromPool()` (checked on the fork with a mocked revert), so rejecting the call would block every sale through the helper.
- A once-per-block rate limit on `burnFromPool()` is not enough. It was built and tested first: the flash-loan transaction fails, but the same loop run with 26,000 SOL of the attacker's own over 68 blocks still took the pair's whole SOL balance on the fork.
- The patch turns off the token's burn-on-sale feature and keeps the mining burn. Keeping burn-on-sale safely means burning the seller's SOU before it reaches the pair, which is a change to the helper.

**Verified with Foundry.** The patched source ([patch/src/1118/TIPToken.sol](patch/src/1118/TIPToken.sol)) is compiled with the on-chain token's compiler settings (solc 0.8.34, optimizer with 1 run, via-IR; the original source reproduces the deployed bytecode with them) and etched over SOU at the fork block ([patch/runtime/](patch/runtime/0xff1abf9b7302e7f5a56c97e94335f544f5200ae9.hex)). `vm.etch` replaces only the code, so the token's storage is kept. [test/SOLAURUM_patch.sol](test/SOLAURUM_patch.sol) runs the Playground exploit ([test/2026-12-SOLAURUM.sol](test/2026-12-SOLAURUM.sol)) against both versions, offline against [anvil_state.json](anvil_state.json):

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-SOLAURUM_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPair` (control, original code) | PASS: attacker keeps 455.846177163796806727 SOL; pair SOL 486.879320979704544162 → 0.023745319667135931 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `ERC20InsufficientBalance`; attacker gets 0 SOL; pair SOL and SOU unchanged, nothing burned |
| `test_patched_loopWithOwnCapitalLoses` (same loop, own 26,000 SOL, one round per block) | PASS: after 10 rounds the pair holds 1,398,177,652.56 SOU, more than the 1,387,167,669.46 after the first buy; selling everything returns 4,132.187345841133313991 of the 26,000 SOL; pair SOL 486.879320979704544162 → 22,354.691975138571230171 |
| `test_patched_sellsStillWorkWithoutPoolBurn` (sales still work) | PASS: two holders sell in the same block and are paid 2.453979823538426800 and 2.020726187471673667 SOL; nothing is burned out of the pair and its reserves stay in sync |
| `test_patched_sellerProceedsMatchOriginal` (seller is paid the same) | PASS: a 50 SOL buy-and-sell round trip returns 2.054819241708346455 SOL on the original and on the patched token; the original then burns 247,226,141.87 SOU out of the pair, the patched token burns none |
| `test_patched_miningBurnStillWorks` (mining burn) | PASS: the mining contract, the admin contract and the owner each burn 1% of the pair's SOU and the pair is synced; the helper's own call burns nothing; other callers still get `!mining` |
| `test_helperRevertsWhenPoolBurnReverts` (why skip, not reject) | PASS: on the original code, with `burnFromPool()` mocked to revert, `sellTIP()` reverts with the same data |

The PoC's own `testExploit` and `testControl_SingleRoundTripNoProfit` still pass.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed token. "Go to the fix" stops on the line in `burnFromPool()` where the sell helper's burn request returns without burning.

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
