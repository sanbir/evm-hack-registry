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

**Do not swap a dividend at a price that was moved in the same block: pay it as WBNB instead.** `distributeDividend()` now asks the ALU/WBNB pair whether it has already traded in the current block (the pair's `blockTimestampLast` equals `block.timestamp`). If it has, the holder's pending BNB is not sent into the swap: it is wrapped and paid to the holder as WBNB, at full value. If it has not, the payout swaps to ALU as before, as the first trade on the pair in that block. No storage is added or moved and no external function changes.

```diff
             // do the swap and transfer the token
             if(address(rewardtoken) == WBNB){
                 payable(shareholder).transfer(amount);
+            }else if(rewardPairTradedThisBlock()){
+                // Fix: the pair's price may have been moved inside this block, so do not swap at it.
+                // Pay the holder's BNB as WBNB instead: full value, and it cannot fail or re-enter.
+                IWBNB(WBNB).deposit{value: amount}();
+                IBEP20(WBNB).transfer(shareholder, amount);
             }else{
                 uint256 balanceBefore = rewardtoken.balanceOf(address(this));
```

```diff
+    // Fix: true when the WBNB/reward pair has already traded in the current block, i.e. when its
+    // price may have been moved before this payout (a flash-loaned buy in the same transaction).
+    function rewardPairTradedThisBlock() internal view returns (bool) {
+        (address token0, address token1) = WBNB < address(rewardtoken)
+            ? (WBNB, address(rewardtoken))
+            : (address(rewardtoken), WBNB);
+        // the pair address, computed the way the router's own PancakeLibrary.pairFor does
+        address pair = address(uint160(uint256(keccak256(abi.encodePacked(
+            hex"ff",
+            router.factory(),
+            keccak256(abi.encodePacked(token0, token1)),
+            hex"00fb7f630766e6a796048ea87d01acd3068e8ff67d078148a3fa3f4a84f69bd5" // PancakeSwap V2 init code hash
+        )))));
+        (, , uint32 blockTimestampLast) = IDEXPair(pair).getReserves();
+        return blockTimestampLast == uint32(block.timestamp % 2**32);
+    }
```

The patch also declares the two interfaces these calls need (`IDEXPair.getReserves()` and `IWBNB.deposit()`) at the end of the file.

**Why it stops the exploit.** The attack needs the 60 payouts to buy ALU right after the attacker's own 370 WBNB buy, inside one transaction. That buy changes the pair's reserves, and a PancakeSwap V2 pair records the time of every reserve change in `blockTimestampLast`. So each forced payout sees that the pair has traded in this block and pays WBNB instead of swapping: nothing is bought at the inflated price and nothing is added to the pair. The attacker's sell-back then returns 369.420836838596255258 of the 370 WBNB, the flash loan plus its fee cannot be repaid, and the transaction reverts. The attacker gets 0 WBNB (0.889746247966638010 before the fix) and the holders keep their 1.670600383560132725 BNB of pending dividends. With the attacker's own capital instead of a flash loan nothing reverts, and the result is the same: the 60 holders receive exactly 1.670600383560132725 WBNB and the round trip loses 0.579163161403744742 WBNB.

**Why not a revert, and why not a plain minimum output.** The CRYPT token calls `distributor.setShare()` inside `try`/`catch`. A payout that reverts is swallowed there, and the holder's share is then not updated for that transfer, so the fix must not revert. Paying WBNB cannot fail for any holder and makes no call into the holder. A minimum output only helps if it is computed from a price the caller cannot move, and the distributor has no such price: a quote read from the pair in the same call (for example `router.getAmountsOut`) is already inflated. The swap keeps `amountOutMin = 0`, which is now harmless inside one block: the swap runs only when no reserve change happened in this block before it.

**What it does not do.** It stops a price moved in the same block, which is what a flash loan needs. It does not stop an attacker who moves the price with their own capital in one block and forces the payouts in a later one; that attacker is exposed to arbitrage in between. A minimum output taken from a time-weighted price (an oracle the contract does not have today) is the stronger defence. The permissionless trigger also remains: a zero-amount `transferFrom` still pays a holder's dividend early, but now always at full value or at a price nobody moved in that block. `blockTimestampLast` is in whole seconds, so where two blocks share a timestamp the check also treats a trade from the earlier block as a trade in this one, which only makes it stricter.

**Provenance.** No fix by the project was found: a web search for a post-mortem or a fixed redeploy returned nothing, and the incident is known from the alert by [@_sikk718](https://x.com/_sikk718/status/2133556388773458021). The fix above is ours, written against the distributor's source verified on BscScan. The pair address is computed with PancakeSwap V2's init code hash, as the router itself does; the distributor's router is set once in the constructor and is the PancakeSwap V2 router.

**Verified with Foundry.** The patched source ([patch/src/TheCryptSpaceDividendDistributor.sol](patch/src/TheCryptSpaceDividendDistributor.sol)) is compiled with the on-chain contract's exact settings (solc 0.8.7, optimizer off; the original source reproduces the deployed bytecode) and etched over the distributor at the fork block ([patch/runtime/](patch/runtime/0x4c89ab774cd0bc95afb0d9abc641a2e13f211046.hex)). `vm.etch` replaces only the code, so the distributor's storage and BNB are preserved. [test/TheCryptSpace_patch.sol](test/TheCryptSpace_patch.sol) runs the Playground exploit ([test/2026-12-TheCryptSpace.sol](test/2026-12-TheCryptSpace.sol)) against both versions:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-TheCryptSpace_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_forcedPayoutsAtInflatedPrice` (control, original code) | PASS: the holders' 1.670600383560132725 BNB buys 34,228.92 ALU instead of 347,815.43; attacker keeps 0.889746247966638010 WBNB |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the attack reverts; attacker gets 0 WBNB; the distributor's BNB, the 1.670600383560132725 BNB of pending dividends and the holders' ALU are unchanged |
| `test_patched_forcedPayoutsPayFullValue` (same three steps with own capital, patched code) | PASS: the 60 holders receive 1.670600383560132725 WBNB and 0 ALU; every share is still updated; the attacker ends with 369.420836838596255258 of 370 WBNB |
| `test_patched_honestClaimStillPaysALU` (functionality) | PASS: a holder's `claimDividend()` swaps 0.311820905378833696 BNB to 65,442.98 ALU, exactly the pair's quote; a second claim in the same block is paid 0.311802769407284741 WBNB; a claim in a later block is paid in ALU again |

The two original tests in the folder (`testExploit`, `testControl_NoForcedPayoutsNoProfit`) still pass.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" jumps to the new branch in `distributeDividend()` that finds the pair already traded in this block and pays the dividend as WBNB instead of swapping it.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-TheCryptSpace_exp -vv
```

`testExploit` asserts the attacker nets exactly 0.889746247966638010 WBNB, that the distributor's BNB fell by the 60 holders' full pending dividends, and that the ALU those holders received is less than a tenth of what their BNB would fairly buy. `testControl_NoForcedPayoutsNoProfit` runs the same buy-and-sell round trip of the loan size without the forced payouts and asserts it loses WBNB, isolating the no-minimum-output forced payouts as the sole source of profit.
