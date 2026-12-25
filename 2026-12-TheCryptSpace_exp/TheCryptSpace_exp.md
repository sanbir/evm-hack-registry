# TheCryptSpace — dividend payouts swap holders' BNB to ALU with no minimum output, and anyone can trigger them

> **Vulnerability classes:** vuln/defi/missing-slippage · vuln/access-control/unprotected-function · vuln/defi/price-manipulation
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks BNB Chain at block 139,750,026 and `[PASS] testExploit` plus `[PASS] testControl_NoForcedPayoutsNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | The 60 holders' **1.670600383560132725 BNB** of pending dividends were swapped to **34,228.92 ALU** where the same BNB would have bought **347,815.43 ALU** — about **1.5 BNB of value** lost to the holders. The attacker kept **0.889746247966638010 WBNB**. |
| **Vulnerable contract** | TheCryptSpace dividend distributor [`0x4C89aB774cD0bc95AfB0d9ABc641A2E13f211046`](https://bscscan.com/address/0x4c89ab774cd0bc95afb0d9abc641a2e13f211046#code) (`distributeDividend`) |
| **Victim** | The 60 CRYPT holders with pending dividends. CRYPT token [`0x9C0C8156b268A4432191A282BdF4287019526cCe`](https://bscscan.com/address/0x9c0c8156b268a4432191a282bdf4287019526cce#code), reward token ALU [`0x8263cD1601FE73C066bf49cc09841f35348E3be0`](https://bscscan.com/address/0x8263cd1601fe73c066bf49cc09841f35348e3be0) |
| **Attacker** | [`0x81201f6a455383c3067d6d16c6983b80928824c2`](https://bscscan.com/address/0x81201f6a455383c3067d6d16c6983b80928824c2) |
| **Attack tx** | [`0xc713a5b506cdbec8e31b4d5aa60702d9b23eecfd819139c3ea949e0acd325cca`](https://bscscan.com/tx/0xc713a5b506cdbec8e31b4d5aa60702d9b23eecfd819139c3ea949e0acd325cca) |
| **Chain / block / date** | BNB Chain / fork block **139,750,026** (one block before the attack tx) / 2026-12-16 |

## TL;DR

TheCryptSpace pays its holders' dividends in ALU (Altura). The dividend distributor holds each holder's dividend as BNB and, when the holder is paid, swaps that BNB to ALU on PancakeSwap V2 with a **minimum output of 0** and forwards the ALU. The payout is triggered by any CRYPT transfer **from** the holder: the token's transfer hook calls `distributor.setShare(sender, balance)`, which pays the pending dividend first. A `transferFrom` of **amount 0 needs no allowance**, so anyone can force any holder's payout at any moment.

The attacker flash-borrows 370 WBNB from the PancakeSwap V3 USDT/WBNB pool, buys ALU with the whole loan so the ALU/WBNB price is about **ten times higher**, then calls `CRYPT.transferFrom(holder, CRYPT pair, 0)` for 60 holders with pending dividends. For each holder the distributor buys ALU at the raised price with no slippage guard (1.6706 BNB buys 34,229 ALU where it would have bought 347,815), pushing the price further up. The attacker then sells its ALU back into the same pair, repays the loan, and keeps what the 60 forced buys added to the pool.

Reproduction: one flash-loaned round trip nets **0.889746247966638010 WBNB**. The negative control runs the same buy-and-sell round trip of the loan size **without** the 60 forced payouts and only pays fees and price impact, *losing* WBNB — so the forced, no-minimum-output payouts are the entire source of the gain.

## The call

```solidity
function distributeDividend(address shareholder) internal {
    ...
    } else {
        uint256 balanceBefore = rewardtoken.balanceOf(address(this));
        address[] memory path = new address[](2);
        path[0] = WBNB;
        path[1] = address(rewardtoken);
        router.swapExactETHForTokensSupportingFeeOnTransferTokens{value: amount}(
            0,                                        // @> amountOutMin = 0: no slippage protection
            path,
            address(this),
            block.timestamp
        );
        rewardtoken.transfer(shareholder, rewardtoken.balanceOf(address(this)).sub(balanceBefore));
    }
}
```

The swap sends the holder's pending BNB into the ALU/WBNB pool with `amountOutMin = 0`, so it accepts any price. Because a zero-value `transferFrom` triggers this payout and needs no allowance, the attacker chooses the exact moment — right after their own flash-loaned buy has inflated the ALU price — and forces 60 holders through it in one transaction.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as PancakeV3
    participant P as ALUpair
    participant C as CRYPT
    participant D as Distributor
    A->>V: flash loan 370 WBNB
    A->>P: buy ALU and pump price 10x
    loop 60 holders
        A->>C: transferFrom holder pair 0
        C->>D: setShare pays the dividend
        D->>P: swap holder BNB to ALU min 0
    end
    A->>P: sell ALU back for more WBNB
    A->>V: repay flash loan and keep the rest
```

## Fix

**Give the forced swap a real minimum output, priced from a source the caller cannot move inside the transaction.** The defect is the hardcoded `0` third argument (the swap's `amountOutMin`). Replace it with a minimum derived from a manipulation-resistant reference — a TWAP oracle or a project-maintained fair price — so that when the ALU/WBNB spot has been pumped, the forced swap returns fewer ALU than the floor and **reverts** instead of overpaying.

```diff
         uint256 balanceBefore = rewardtoken.balanceOf(address(this));
         address[] memory path = new address[](2);
         path[0] = WBNB;
         path[1] = address(rewardtoken);
+        // Floor the output at a manipulation-resistant fair price (e.g. a TWAP oracle),
+        // NOT the current spot the caller can move with a flash loan in the same tx.
+        uint256 minOut = fairRewardOut(amount);
         router.swapExactETHForTokensSupportingFeeOnTransferTokens{value: amount}(
-            0,
+            minOut,
             path,
             address(this),
             block.timestamp
         );
```

**Why it stops the exploit.** Each of the 60 forced payouts is a BNB→ALU buy that only loses value because it executes at the price the attacker's flash-loaned buy just inflated. A `minOut` anchored to a fair ALU price makes every one of those swaps revert while the pool is pumped: no holder's BNB is converted at the bad rate, the ALU reserve is never loaded up at an inflated price, and the attacker's sell-back finds no extra WBNB — exactly like the negative-control round trip, which already nets a loss once the forced payouts are removed.

A spot-derived minimum (for example `router.getAmountsOut(amount, path)` read in the same call) is **not** a fix: the attacker pumps the price *before* triggering the payout, so a spot reference is already inflated and the lenient minimum still passes. The floor must come from a price the attacker cannot move within the transaction. Two deeper mitigations address the other half of the defect — the permissionless trigger: make the transfer hook skip the dividend payout for zero-value transfers, or move dividends to a pull model where only the holder (or an authorized keeper) can realize their own payout. Any of these alone defeats the reproduced attack; the slippage floor is the smallest change at the named defect.

> **Provenance.** The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2133556388773458021). The distributor source is verified on BscScan; no fixed redeploy was found, so the Solidity above is the recommended patch, not something the project is known to have shipped. A compiled etched-patch variant is not provided because a robust fix needs an external fair-price source (a one-line spot read would be bypassed in the same transaction), which is more than a single etchable code point.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-TheCryptSpace_exp -vv
```

`testExploit` asserts the attacker nets exactly 0.889746247966638010 WBNB, that the distributor's BNB fell by the 60 holders' full pending dividends, and that the ALU those holders received is less than a tenth of what their BNB would fairly buy. `testControl_NoForcedPayoutsNoProfit` runs the same buy-and-sell round trip of the loan size without the forced payouts and asserts it loses WBNB, isolating the no-minimum-output forced payouts as the sole source of profit.
