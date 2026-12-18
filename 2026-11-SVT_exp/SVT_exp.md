# SVT — taxed sells burn the pair's own reserve

> On 27 November 2026 the SVT token on BNB Chain let a seller burn SVT out of the PancakeSwap SVT/WBNB pair and then `sync` the pair. Repeating that raised the SVT price without paying WBNB, and the same tokens were sold back into the thinned pool.
>
> **Vulnerability classes:** vuln/defi/reserve-manipulation · vuln/logic/fee-on-transfer

---

## TL;DR

On every taxed sell, SVT's `_burnFromPool` reduces the pair's SVT balance by up to 3% and calls `pair.sync()`. The WBNB reserve is untouched, so the spot price of SVT rises by the burn alone. The seller can skim the tokens just sold, sweep them back out of the router, and repeat. After 185 rounds the pair's SVT reserve sits near its 100 SVT floor while it still holds about 103 WBNB. Dumping the stock takes that WBNB.

The reproduction flash-borrows 112.499 WBNB, buys the stock through the router so the transfer is not classified as a buy, runs the burn loop, and dumps. The Playground, which buys its 1 SVT LP seed instead of being dealt it, keeps **102.437753057556076163 WBNB** and leaves the pool under 1 WBNB. The Foundry suite logs 102.437715467240565497 WBNB.

---

## Key information

| | |
|---|---|
| **Chain / block / date** | BNB Chain, block 135822760 (one block before the transaction), 2026-11-27 |
| **Victim** | SVT `0x8346dE321D8a9984d047DBef7110a133F631A074`, pair `0x696827A935346A7448f2d6fEf502F2e48be54962` |
| **Loss** | ~$56.7K. Playground gain 102.437753057556076163 WBNB. Suite log 102.437715467240565497 WBNB. Pool WBNB left: under 1. |
| **Bug class** | A sell fee burns the AMM reserve and syncs it, so the seller moves the price without paying the other asset |
| **Attack tx** | https://bscscan.com/tx/0x5874209ca88a6279a8f6251571f8645405032fc73ad8cb6f532506f0a3234f83 |
| **Fix** | Take the sell fee from the seller's tokens. Do not reduce the pair's balance, and do not `sync` a balance the pair did not trade. |

---

## What happened

SVT is a fee-on-transfer token with a single PancakeSwap V2 pair against WBNB. In phase 1 a normal buy, where the pair sends SVT to the buyer, reverts unless the buyer holds quota tokens. A transfer whose recipient is the router or the pair is not classified as a buy, so it skips the quota check, the 3% tax and the buy-side flash guard.

The historical caller moved 1 SVT onto the contract in an earlier transaction of the same block, then called `start()`. That 1 SVT is only the ticket for a dust LP position. The reproduction buys it with 0.02 WBNB of the flash loan. The pinned snapshot did not include the quota token's code, so the snapshot used here carries a ledger at that address which accepts this one purchase. The large purchase does not use it.

Inside the Moolah flash callback the contract:

1. Buys a little SVT to itself and transfers 1 SVT into the pair. The transfer is a taxed sell, so about 0.97 SVT is left as a surplus above reserves. With 5,000 wei of WBNB, `mint` creates the LP ticket.
2. Swaps 112.377 WBNB for SVT with the recipient set to the Pancake router, then burns 600 wei of LP. `removeLiquidityETHSupportingFeeOnTransferTokens` sends the router its underlying and then transfers the router's whole SVT balance to the caller. That sweep is how the stock arrives without being a buy.
3. Sells about 3.1% of the pair's SVT balance, 185 times. Each sell burns about 3% of the pair's SVT and syncs. `skim` sends the surplus to the router, because skimming to the caller would be a quota-gated buy. One more 600-wei sweep pulls the stock back.
4. Sells the remaining stock through the router into a pool whose SVT reserve is near the 100 SVT floor. The pool's WBNB falls from about 103.17 to under 1.
5. Approves Moolah to pull the flash repayment. The WBNB left over is the gain.

The same buy and the same dump, with the burn loop removed, does not return the WBNB it started with. The price move comes from the burns.

## Root cause

`_burnFromPool` is called from the sell-fee path. It lowers the pair's SVT balance and then calls `sync()`, which writes that lower balance into the reserves. The WBNB side is not updated. The buy path has a guard that the pair's WBNB balance must already exceed its reserve, which stops a flash swap from being classified as a buy. That guard does not run on sells, and the burn is a sell.

The loop that reaches it is:

```solidity
SVT.transfer(address(PAIR), amount); // taxed sell -> burn pair SVT, then sync
PAIR.skim(address(ROUTER));
```

Skim and the router sweep put the sold tokens back in the caller's hands, so the cost of a round is the fee, not the tokens. The pair's SVT reserve falls anyway. Ownership of SVT is renounced. The functions used here are all public.

## Why it matters

Liquidity providers in the SVT/WBNB pair lose the WBNB. The measured round trip keeps about 102.44 WBNB and leaves the pair with about 0.73 WBNB. The headline figure reported for the incident is about $56.7K. Anyone who can sell the token can run the same loop for as long as the pair's SVT balance is above the 100 SVT floor. The 90,000 SVT burn cap is what eventually stops it, and in this block it had not been reached.

## How it was fixed

Charge the fee by reducing what the seller receives. Leave the pair's balance alone unless the pair itself is the counterparty of a normal transfer, and do not call `sync` after a balance change the pair did not initiate. A reserve update has to follow a real swap, not a third-party burn.

```mermaid
sequenceDiagram
    participant Attacker
    participant Moolah
    participant Router as PancakeRouter
    participant Pair as SVT/WBNB pair
    participant SVT

    Attacker->>Moolah: flashLoan 112.499 WBNB
    Attacker->>Router: buy 1 SVT of seed
    Attacker->>Pair: mint dust LP with 1 SVT
    Attacker->>Router: buy stock, recipient = router
    Attacker->>Router: removeLiquidity sweeps the stock out
    loop 185 sells
        Attacker->>SVT: transfer slice to the pair
        Note over SVT: burn pair SVT and sync
        Attacker->>Pair: skim surplus to the router
    end
    Attacker->>Router: sweep the stock back
    Attacker->>Router: dump stock for WBNB
    Attacker->>Moolah: repay
    Attacker->>Attacker: keep the WBNB
```

## Fix

**Stop taxed sells from burning the pair's SVT and syncing it.** The sell branch of
`_takeFeeAndBurn` no longer calls `_burnFromPool`, so a sell costs the seller the 3% fee and
nothing else. The token never lowers the pair's SVT balance and then calls `sync()`. Nothing else
changes: no storage layout change, no interface change, the buy path, the quota check and the fee
split are untouched.

```diff
         emit Transfer(from, address(this), fee);
         received = amount - fee;
 
-        // 卖出销毁:只要累计未达 9 万就一直烧(即使已进二阶段也继续),烧不完挂账
-        if (isSell && totalSellBurned < BURN_TARGET) {
-            uint256 burnedNow = _burnFromPool(received);
-            if (totalSellBurned < BURN_TARGET && received > burnedNow) pendingPoolBurn += received - burnedNow;
-        }
+        // FIX: a taxed sell no longer burns SVT out of the pair and sync()s it. Burning the pair's
+        // SVT while its WBNB stays put raised the price without anyone paying for it, and the seller
+        // skimmed the sold tokens back. The 3% fee above is now the whole cost of a sell: the pair's
+        // reserves move only through its own swap, mint and burn. Nothing adds to pendingPoolBurn
+        // any more, so _burnFromPool (which burns the pair's balance and syncs) is not reached.
     }
```

**Why it stops the exploit.** The burn loop only pays because each sell shrinks the pair's SVT
reserve while the WBNB reserve stays put. With the fix a sell into the pair is just a transfer
minus the 3% fee: `skim` still hands the pushed tokens back, but the reserve does not move, so each
round only burns the attacker's fee. The stock runs out after 36 rounds instead of 185, the pair
still holds about 36,000 SVT, and the dump of the remaining 37,929 SVT fetches 108.845 WBNB, less
than the 112.377 WBNB the stock cost. The callback cannot repay the 112.499 WBNB flash loan,
Moolah's pull reverts with `transferFrom reverted`, and the pool keeps its 103.17 WBNB.

**Provenance.** No post-mortem, fix commit or fixed redeploy of SVT was found: public reports of the
incident give the loss (about $56.7K) but no exploit vector, and no new SVT contract is verified. So
the "How it was fixed" section above describes the fix that is needed, not one the team is known to
have shipped. The patch is derived from the verified source and removes the cause named in the root
cause above, the sell-side `_burnFromPool(received)` call. `_burnFromPool` stays in the contract but
is no longer reached: its only other caller, `_processPoolBurn`, burns `pendingPoolBurn`, which only
the removed branch increased and which is 0 at the fork block. Moving the burn onto the seller's
tokens instead would not work, because the burn equals the amount sold (capped at 3% of the pair),
so it would take almost the whole sale. The router-recipient purchase that skips the phase-1 quota
check is a separate weakness and is not changed; without the reserve burn it does not pay.

**Verified with Foundry.** The patched source ([patch/src/svtv2.sol](patch/src/svtv2.sol)) is
compiled with the on-chain contract's exact compiler settings (solc 0.8.34; the unpatched source
reproduces the on-chain bytecode) and etched over the live SVT token at the fork block
([patch/runtime/](patch/runtime/0x8346de321d8a9984d047dbef7110a133f631a074.hex)).
[test/SVT_patch.sol](test/SVT_patch.sol) runs the attack from `test/SVT_exp.sol` against both
versions:

```bash
_shared/run_poc.sh 2026-11-SVT_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_burnLoopDrainsPool` (control, original code) | PASS: 185 rounds, 102.437715467240565497 WBNB kept, pool left with 0.728 WBNB |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `flashLoan` reverts with `transferFrom reverted`; pool reserves stay 75,085.21 SVT / 103.17 WBNB, attacker keeps 0 WBNB, nothing burned |
| `test_patched_burnLoopNoLongerMovesReserve` (same steps, own WBNB) | PASS: 36 rounds leave the SVT reserve at 35,985.68 (only the dust LP sweep moves it, by 7,771 wei); 112.499 WBNB in, 108.950 WBNB out |
| `test_patched_honestSellPaysFeeOnly` (token still works) | PASS: selling 100 SVT through the router pays 0.1328 WBNB; 3 SVT fee to the token, 97 SVT to the pair, the reserve tracks the swap, no burn |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" stops on the first burn-loop sell, which now
ends right after the fee.
