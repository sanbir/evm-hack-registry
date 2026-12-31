# SpaceDog — the vault re-runs the same pending order on every empty call

> **Vulnerability classes:** vuln/logic/order-replay · vuln/defi/missing-slippage
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this project folder](.). Full verbose trace: [output.txt](output.txt). The trace forks BNB Chain at block 138,485,456 and `[PASS] testExploit` plus `[PASS] testControl_EmptyCallsNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **52 SPCXB** drained from the vault (~7.1K USDT at the pool price). The attack contract netted **6,480.593007692511973223 USDT** on the representative transaction; a second transaction in a later block repeated it for 51 calls / ~6,323.99 USDT |
| **Vault** | SpaceDog vault (BeaconProxy, implementation unverified) [`0xcc1e0d026fbdd2aead60b7ac0a89253251285ccf`](https://bscscan.com/address/0xcc1e0d026fbdd2aead60b7ac0a89253251285ccf) |
| **Beacon / impl** | beacon [`0x06bab65c5fe23e1acb53f8d1730130732c3e0b6f`](https://bscscan.com/address/0x06bab65c5fe23e1acb53f8d1730130732c3e0b6f), implementation at the attack `0xbaefa2b1aac7bd5c60a46ecc8ebaac28392cfc3d` |
| **SPCXB token** | [`0xbe9d156892e55e7154bcd3cb0fea677f9d3103e1`](https://bscscan.com/address/0xbe9d156892e55e7154bcd3cb0fea677f9d3103e1) |
| **Example tx** | [`0x9b422767311cd725091b7c28ff4acc1c7429737b09824315588be1e40c582061`](https://bscscan.com/tx/0x9b422767311cd725091b7c28ff4acc1c7429737b09824315588be1e40c582061) |
| **Chain / block / date** | BNB Chain (chainId 56) / fork block **138,485,456** (one block before the attack tx) / 2026-12-10 |

## TL;DR

The SpaceDog vault holds the SPCXB of the SpaceDog meme token (listed on Flap) and carries a standing order to swap one SPCXB with a minimum out of 2 wei. Calling the vault with empty calldata — anyone can — makes it read that order and swap 1 SPCXB through the PancakeSwap V3 router along SPCXB → USDT → WBNB (0.25% pools). The order is read again, not consumed, so the same empty call can be repeated until the vault's SPCXB runs out (52 calls in this transaction, 51 in the next), and the 2-wei minimum out leaves the realized price unchecked.

The attacker flash-borrows 200,000 USDT from Lista Moolah and buys WBNB in the USDT/WBNB 0.25% pool first, pushing WBNB's price up. Every subsequent empty call makes the vault sell 1 SPCXB for USDT and buy that expensive WBNB with it, so the vault receives only a few wei of WBNB and the USDT it produced stays in the pool. After 52 calls the attacker sells the WBNB back, scoops the USDT the vault's swaps left behind, and repays the loan. The leftover 6,480.59 USDT is the profit.

The negative control runs the same 52 empty calls with no price manipulation around them: the vault still sells its SPCXB, but a passive caller gains nothing. The profit lives entirely in the price sandwich, which the repeatable, price-blind order makes possible.

## The call

```solidity
// The vault re-runs its pending one-SPCXB order on every empty call; nothing marks the order filled.
(bool ok,) = VAULT.call(""); // @> repeatable, with a 2-wei minimum out, so the price is unchecked
```

## Diagram

```mermaid
sequenceDiagram
    participant E as Exploit
    participant M as Moolah
    participant P as UsdtWbnbPool
    participant V as SpaceDogVault
    E->>M: flash borrow 200000 USDT
    E->>P: buy WBNB and push its price up
    loop 52 empty calls
        E->>V: call with empty calldata
        V->>P: sell 1 SPCXB then buy dear WBNB
    end
    E->>P: sell the WBNB back and take the USDT
    E->>M: repay 200000 USDT
    E->>E: keep 6480 USDT
```

## Fix

**Consume the pending order so a single empty call can execute it at most once, and quote a real minimum out instead of 2 wei.** The drain turns on repetition: the vault reads its standing order and swaps, but never marks it filled or decrements its remaining amount, so the attacker replays the same empty call 52 times. Marking the order filled (or reducing its remaining size) before the swap makes a second empty call a no-op, which caps the vault's exposure at a single 1-SPCXB swap. Replacing the 2-wei `amountOutMinimum` with a fair quote additionally stops that one swap from being sandwiched.

The SpaceDog vault's implementation is **not verified on BscScan**, so the diff below is written against the behaviour the on-chain trace shows — a fallback that reads a stored order and routes it through PancakeSwap V3 — and is a **recommendation**, not a change the protocol is known to have shipped:

```diff
 // Executed on an empty (fallback) call to the vault.
 function _executePendingOrder() internal {
     Order storage o = orders[pendingOrderId];
-    // Reads the order and swaps, but never consumes it and accepts any price.
-    router.exactInput(
-        _path(SPCXB, USDT, WBNB), address(this), o.amountIn, /* amountOutMinimum */ 2
-    );
+    // Consume the order first, so a repeated empty call cannot re-run it.
+    require(o.amountIn > 0, "order already filled");
+    uint256 amountIn = o.amountIn;
+    o.amountIn = 0;
+    // Require a fair minimum out, so the realized price cannot be sandwiched.
+    uint256 minOut = _fairQuote(amountIn);
+    router.exactInput(
+        _path(SPCXB, USDT, WBNB), address(this), amountIn, minOut
+    );
 }
```

**Why it stops the exploit.** With the order consumed on first use, the first empty call swaps 1 SPCXB and sets `o.amountIn = 0`; the remaining 51 calls revert with `"order already filled"`, so the loop cannot drain the vault and the whole flash-loan transaction unwinds. Even without the replay, the fair `minOut` makes the single remaining swap revert whenever the attacker has pushed WBNB away from its honest price, so the sandwich yields nothing. Either guard alone blocks the realized attack; both together remove the root cause.

**Provenance.** The incident was flagged on X ([@_sikk718](https://x.com/_sikk718/status/2133111441993679289)). The same day, the beacon's implementation was replaced (block 138,552,985, to `0xaedacea4...`) and 103 SPCXB were returned to the vault ([tx `0x525d2a00...`](https://bscscan.com/tx/0x525d2a0008cf72584e8e44ce3bf4f2047cb64bb559b4e380f5fbae05b5ca803c), 2026-12-10 17:54:32 UTC). No fixed, verified source was published, so the Solidity above is ours, written to the observed behaviour.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-SpaceDog_exp -vv
```

`testExploit` asserts the attacker nets exactly 6,480.593007692511973223 USDT and the vault loses exactly 52 SPCXB. `testControl_EmptyCallsNoProfit` triggers the same order 52 times with no price sandwich and asserts a passive caller gains neither USDT nor WBNB.
