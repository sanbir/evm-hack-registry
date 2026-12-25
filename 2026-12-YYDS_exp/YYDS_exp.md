# YYDS — a public trading proxy trades a treasury Safe's funds at the caller's manipulated spot price

> **Vulnerability classes:** vuln/oracle/spot-price-manipulation · vuln/defi/treasury-counter-trade-no-reference-check · vuln/access-control/unprotected-trading-entry
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks BNB Chain at block 139,464,517 and `[PASS] testExploit` plus `[PASS] testControl_NoPricePushNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **69,121.664448118285291177 USDT** (~69.1K, swapped on-chain to 161.85 BNB). The Gnosis Safe lost **61,588.35 USDT** and **33.48M YYDS**; the YYDS/USDT pair lost **~7,533 USDT**. The seedless Playground nets the same 69,121.664448 USDT. |
| **Vulnerable contract** | YYDS trading proxy [`0x812b8b239e551fbe987d02E6c7fcBC5e49894880`](https://bscscan.com/address/0x812b8b239e551fbe987d02e6c7fcbc5e49894880) (ERC1967 proxy; implementation `0x1f4671e52d5902e75953c8b05d48a8945cefcfb7`, not verified) |
| **Victim** | Gnosis Safe [`0x5A1204f50857f4Ce152A2E11401d68D30aEb7d14`](https://bscscan.com/address/0x5a1204f50857f4ce152a2e11401d68d30aeb7d14) that funds and approves the proxy |
| **Attack tx** | [`0xeef71d0eb5513e120ba11a70b7fd8a36cb567ce0af35e65994f4ab85f24701f1`](https://bscscan.com/tx/0xeef71d0eb5513e120ba11a70b7fd8a36cb567ce0af35e65994f4ab85f24701f1) |
| **Chain / block / date** | BNB Chain / fork block **139,464,517** (one block before the attack tx) / 2026-12-15 |

## TL;DR

The YYDS trading proxy is a public entry point for trading YYDS. After the caller's own swap on the YYDS/USDT PancakeSwap pair, it makes the **opposite** trade with the funds of a Gnosis Safe that has approved it, sized from the pair's **current** reserves:

- **buy** (selector `0x7ddbdfee`): the Safe sells YYDS into the pair and the caller takes 91.125% of their USDT back.
- **sell** (selector `0x17961b24`): the Safe pays USDT into the pair and buys YYDS back.

No reference-price check gates these trades, so the proxy will trade the Safe's treasury at whatever spot price the caller has just set on the pair. The attacker sandwiches the Safe inside one flash-loaned transaction: crash the YYDS price with 60 proxy buys, push it back up with a direct swap, then force 12 proxy sells that make the Safe buy its YYDS back at the inflated price.

Reproduction: one no-fee flash loan of 500,000 USDT from Lista DAO Moolah nets **69,121.66 USDT**. A benign control that runs the same proxy buy/sell round trip **without** the price push loses **85,033.54 USDT** to fees — so the mid-attack price manipulation is the entire source of the gain.

## The call

The proxy sizes and executes the Safe's counter-trade straight from the pair's live reserves, with no reference-price guard (reconstructed from the unverified implementation — the two selectors are called directly in the PoC):

```solidity
// proxy sell (selector 0x17961b24), conceptually:
function sell(uint256 yydsIn, uint256 minOut, uint256 deadline) external {
    (uint112 rUsdt, uint112 rYyds,) = pair.getReserves();   // @> live spot reserves, attacker-controlled
    uint256 usdtOut = quoteOut(yydsIn, rYyds, rUsdt);        // caller's leg
    // the Safe's opposite leg, sized from the SAME live reserves:
    safe.transferFrom(/* USDT */, address(pair), safePays(rUsdt, rYyds)); // @> no reference-price check
    pair.swap(/* buy YYDS back for the Safe */);
}
```

Because `getReserves()` is the only price source, a caller who moves the pair's price immediately before calling `sell` makes the Safe overpay: it buys YYDS back at ~0.9 USDT that the same attacker had just made it sell at ~0.008 USDT.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant M as Moolah
    participant X as Proxy
    participant S as Safe
    participant P as Pair
    A->>M: flash loan 500000 USDT no fee
    loop 60 buys
        A->>X: buy via proxy
        X->>S: Safe sells YYDS into pair cheap
    end
    A->>P: direct swap pushes YYDS price up
    loop 12 sells
        A->>X: sell via proxy
        X->>S: Safe buys YYDS back expensive
    end
    A->>P: dump remaining YYDS
    A->>M: repay flash loan
```

## Fix

**Reject proxy trades when the pair's spot price has been pushed away from a trusted reference price.** The proxy must not treat the pair's instantaneous reserves as the price of record: a single swap can move them. Before trading the Safe's funds, require the live spot price to sit inside a tolerance band around a reference that cannot be moved within the transaction — a TWAP of the pair or a configured feed. A manipulated spot price then falls outside the band and the Safe's counter-trade reverts.

```diff
 function sell(uint256 yydsIn, uint256 minOut, uint256 deadline) external {
     (uint112 rUsdt, uint112 rYyds,) = pair.getReserves();
+    // The live reserves are attacker-movable; refuse to trade the Safe's funds
+    // when spot has been pushed off the reference price.
+    uint256 spot = uint256(rUsdt) * 1e18 / uint256(rYyds);
+    uint256 ref  = referencePrice();                 // TWAP / trusted feed, NOT the live reserves
+    require(spot <= ref * (1e4 + maxDeviationBps) / 1e4
+         && spot >= ref * (1e4 - maxDeviationBps) / 1e4, "price out of band");
     uint256 usdtOut = quoteOut(yydsIn, rYyds, rUsdt);
     safe.transferFrom(USDT, address(pair), safePays(rUsdt, rYyds));
     pair.swap(/* buy YYDS back for the Safe */);
 }
```

**Why it stops the exploit.** The drain needs the YYDS price to be ~100x higher during the 12 sells than during the 60 buys. With a reference-price band, the mid-attack direct swap that inflates the pair price pushes spot outside the band, so every forced buyback reverts and the Safe never overpays. The intended behaviour — trading YYDS at a fair market price — is preserved whenever the pair price is near the reference. This mirrors the negative-control result: with no price gap between the sells and the buys, the round trip only pays fees and loses money.

> **Provenance.** The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2132822151648657542). The proxy implementation (`0x1f4671e5..`) is **not verified** on BscScan and its two trading selectors have no published signature, so the Solidity above is a reconstruction of the vulnerable trade step and the recommended patch, not source the project is known to have shipped. The PoC calls the live selectors directly and reproduces the loss to the wei without relying on any reconstructed source.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-YYDS_exp -vv
```

`testExploit` flash-borrows 500,000 USDT, sandwiches the Safe through the proxy, and asserts the attacker nets exactly 69,121.664448118285291177 USDT (the figure the attack transaction swapped to BNB). `testControl_NoPricePushNoProfit` runs the same proxy buy/sell round trip **without** the mid-attack price push and asserts it loses money, isolating the spot-price manipulation as the sole source of the attacker's gain.
