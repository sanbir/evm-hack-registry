# MemeNation — a dividend payout swaps holders' BNB with no minimum output, triggerable by a 0-token transfer

> **Vulnerability classes:** vuln/defi/no-slippage-protection · vuln/access-control/unprotected-function · vuln/defi/sandwich
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks BNB Chain at block 139,936,775 and `[PASS] testExploit` plus `[PASS] testControlNoForcedPayout`.

---

## Key info

| | |
|---|---|
| **Loss** | **0.345491803392314564 WBNB** kept by the attacker; MemeNation spent **0.590718323011710338 BNB** of its holders' dividends buying SHIB at the attacker's inflated price in this tx. The same attack ran in two more txs the same day (0.5907 + 1.6359 + 0.6925 ≈ 2.919 BNB of dividends spent). The seedless Playground nets the same 0.345491803392314564 WBNB. |
| **Vulnerable contract** | MemeNation (MEMEN) [`0xeF9a61e7A7c4D2249c740c4c0458c992598c4714`](https://bscscan.com/address/0xef9a61e7a7c4d2249c740c4c0458c992598c4714#code) |
| **Victim** | MemeNation holders, whose BNB dividends are swapped to the reward token (SHIB) at the attacker's price |
| **Attack tx** | [`0x79e16a5a2744258b0af95794297a5c27fc6cfe81665add58ba5e8fdeefd6b70b`](https://bscscan.com/tx/0x79e16a5a2744258b0af95794297a5c27fc6cfe81665add58ba5e8fdeefd6b70b) |
| **Chain / block / date** | BNB Chain / fork block **139,936,775** (one block before the attack tx) / 2026-12-17 |

## TL;DR

MemeNation swaps holders' BNB dividends for a reward token with a minimum output of 0, and anyone can trigger that swap by transferring 0 tokens. An attacker raised the reward token's price with a flash loan, forced 49 such buys at that price and sold into them, keeping 0.345491803392314564 WBNB.

MemeNation credits its holders with BNB dividends and pays them out in the current reward token (SHIB at the attack block; the contract rotates between three reward tokens every 5 minutes): it swaps the dividends for that token and forwards it to the holders. That swap is driven from the token's own `_transfer`: **every** transfer that is not from or to an excluded address ends in `_autoPayout()`, which sums the unpaid BNB dividends of the next `AutoPayoutCount` (5) holders and buys SHIB with `swapExactETHForTokensSupportingFeeOnTransferTokens(0, ...)` — **amountOutMin 0**. A transfer of **0 tokens** still satisfies the trigger, so anyone can make the contract buy SHIB again and again, for as long as the next holders in the payout list have unpaid dividends, at whatever price the SHIB/WBNB pool has at that instant, with no slippage floor.

That is a textbook sandwich. The attacker flash-borrows 82.78 WBNB from Aave V3, buys SHIB to push the SHIB/WBNB price up, then sends `transfer(recipient, 0)` 49 times. Each 0-token transfer forces MemeNation to spend up to five holders' BNB dividends buying SHIB at the inflated price, with no minimum-output check to stop it. The attacker then sells the SHIB back into the pool those forced buys paid into and repays the loan.

Reproduction: one flash-loaned round trip has MemeNation spend **0.590718 BNB** of holders' dividends and leaves the attacker with **0.345491803392314564 WBNB** of profit — both equal to the on-chain attack tx to the wei. The negative control runs the same WBNB→SHIB→WBNB round trip **without** the 49 forced payouts: with no sandwiched dividend buys to lift the price, the round trip only pays swap fees and *loses* 0.137940 WBNB — so the forced auto-payout is the entire source of the gain.

## The call

`_autoPayout()` is reached from the token's own transfer path and buys the reward token with a zero minimum output. From the verified source of `MemeNation` (`MemeNation.sol`), trimmed: `_transfer`, `_transferTaxed`, `_autoPayout` and `swapForToken`.

```solidity
contract MemeNation is IBEP20, Ownable {
    // ...
    function _transfer(
        address sender,
        address recipient,
        uint256 amount
    ) private {
        // ...
        if (excluded[sender] || excluded[recipient]) {
            _feelessTransfer(sender, recipient, amount);
            return;
        }

        require(block.timestamp >= LaunchTimestamp, "trading not yet enabled");
        _regularTransfer(sender, recipient, amount);
    }

    // ...
    function _transferTaxed(
        address sender,
        address recipient,
        uint256 amount,
        uint256 tax
    ) private {
        uint256 totalTaxedToken = (amount * tax) / TaxDenominator;
        uint256 taxedAmount = amount - totalTaxedToken;

        _removeToken(sender, amount);
        _addToken(address(this), totalTaxedToken);
        _addToken(recipient, taxedAmount);
        emit Transfer(sender, recipient, taxedAmount);
        if (!autoPayoutDisabled) _autoPayout();
    }

    // ...
    function _autoPayout() private Lock {
        // ...
        uint256 currentTotalPayout;
        uint256[MAX_PAYOUTS] memory payouts;
        IBEP20 RewardsToken = IBEP20(getCurrentReward());
        for (uint256 i = 0; i < AutoPayoutCount; i++) {
            uint256 currentIndex = currentPayoutIndex + i;
            if (currentIndex >= _autoPayoutList.length()) break;
            address current = _autoPayoutList.at(currentIndex);
            uint256 payout = getDividents(current);
            currentTotalPayout += payout;
            payouts[i] = payout;
        }

        if (currentTotalPayout == 0) return;
        uint256 tokens = swapForToken(
            currentTotalPayout,
            address(RewardsToken)
        );
        // ...
    }

    function swapForToken(uint256 amount, address RewardsToken)
        private
        returns (uint256 newAmount)
    {
        address[] memory path = new address[](2);
        path[0] = _pancakeRouter.WETH(); //BNB
        path[1] = address(RewardsToken);

        _pancakeRouter.swapExactETHForTokensSupportingFeeOnTransferTokens{
            value: amount
        }(0, path, address(this), block.timestamp);
        newAmount = IBEP20(RewardsToken).balanceOf(address(this));
    }
    // ...
}
```

A transfer between two non-excluded addresses goes from `_transfer` to `_regularTransfer`, which ends in `_transferTaxed`. Its last line calls `_autoPayout()` whatever the amount, 0 included; the only switch is the owner's `autoPayoutDisabled` flag, which was not set. `_autoPayout()` adds up `getDividents()` for the next `AutoPayoutCount` (5) holders in the payout list and hands the total to `swapForToken`, where the first argument of the router call, `amountOutMin`, is the literal `0`. The reward tokens bought go to the contract, and the rest of `_autoPayout()` splits them between those holders in proportion to their dividends.

Two independent defects compose: the trigger is free (a 0-value transfer reaches `_autoPayout`, so there is no cost or rate limit to forcing a buy), and the forced buy has `amountOutMin = 0` (so it fills at any price, including one the same attacker just manipulated). Refusing to pay out on zero transfers would not be enough on its own: a transfer of 1 unit, or `AddFundsAndRedistribute()` called with no value, reaches the same swap. A minimum output only helps if it comes from a price the caller cannot set in the same transaction, and the contract holds no such reference.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as AaveV3
    participant R as Pancake
    participant M as MemeNation
    A->>V: flash loan 82 WBNB
    A->>R: buy SHIB to pump price
    loop 49 zero transfers
        A->>M: transfer 0 MEMEN
        M->>R: buy SHIB with dividends minOut 0
    end
    A->>R: sell SHIB back for more WBNB
    A->>V: repay loan plus premium
```

## Fix

**Skip the automatic dividend payout when the reward pool's price was already moved in the same block.** Before `_autoPayout()` swaps the holders' BNB, it now reads `blockTimestampLast` of the BNB/reward pool the router trades through and returns without swapping if that pool has already traded at the current block timestamp. The dividends are not lost: they stay owed and are paid by a later transfer, or by the holder's own `claim()`. The change adds one check, one private view helper, one constant and a small `IPancakePair` interface (`getReserves()` only); storage layout and the external interface are unchanged.

```diff
         if (currentTotalPayout == 0) return;
+        // The swap below takes whatever price the reward pool has. Skip this payout
+        // when that price was already moved in this block: the dividends stay owed.
+        if (_rewardPoolTradedThisBlock(address(RewardsToken))) return;
         uint256 tokens = swapForToken(
             currentTotalPayout,
             address(RewardsToken)
         );
```

```diff
+    // PancakeSwap V2 pair init code hash, as in the router's PancakeLibrary.pairFor.
+    bytes32 private constant PairInitCodeHash =
+        0x00fb7f630766e6a796048ea87d01acd3068e8ff67d078148a3fa3f4a84f69bd5;
+
+    // True when the BNB/reward pool the router swaps through has already traded
+    // at this block's timestamp, i.e. its price may have been set by the caller.
+    function _rewardPoolTradedThisBlock(address RewardsToken)
+        private
+        view
+        returns (bool)
+    {
+        address bnb = _pancakeRouter.WETH();
+        (address token0, address token1) = bnb < RewardsToken
+            ? (bnb, RewardsToken)
+            : (RewardsToken, bnb);
+        address pool = address(
+            uint160(
+                uint256(
+                    keccak256(
+                        abi.encodePacked(
+                            hex"ff",
+                            _pancakeRouter.factory(),
+                            keccak256(abi.encodePacked(token0, token1)),
+                            PairInitCodeHash
+                        )
+                    )
+                )
+            )
+        );
+        (, , uint32 lastTrade) = IPancakePair(pool).getReserves();
+        return lastTrade == uint32(block.timestamp);
+    }
+
     function swapForToken(uint256 amount, address RewardsToken)
```

**Why it stops the exploit.** The attack needs three steps in one transaction: buy SHIB to raise the price, make MemeNation buy at that price, sell. A PancakeSwap V2 pool stamps `blockTimestampLast` with the block timestamp every time its reserves change, so after the attacker's own SHIB buy the pool carries the current timestamp and every one of the 49 forced payouts returns before the swap. MemeNation spends 0 BNB instead of 0.590718323011710338. With no forced buys in the pool, the SHIB round trip only pays swap fees: 82.778502367143338343 WBNB in, 82.640562345985844234 WBNB out. Aave then tries to pull 82.819891618326910013 WBNB (loan plus premium) from the attack contract, the `transferFrom` fails and the whole transaction reverts.

**Provenance.** This fix is ours; no post-mortem, fixed redeploy or third-party analysis of the incident was found (the incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2136154297394143654)). MemeNation's source is [verified on BscScan](https://bscscan.com/address/0xef9a61e7a7c4d2249c740c4c0458c992598c4714#code) and reproduces the deployed bytecode. Three points on the choice:

- The usual advice is a minimum output from a TWAP or price oracle. The contract has neither, and a minimum computed from the pool's current price would be computed from the price the attacker just set. Refusing to swap at a price set in the same block needs no new state and no trusted reference.
- Skipping the payout only for 0-token transfers is not enough: a transfer of 1 unit, or a call to `AddFundsAndRedistribute()` with no value, reaches the same swap.
- The limit of this fix: it does not stop someone who can move the price in one block and trigger the payout first in the next (a block producer, with their own capital at risk between the two blocks, and at most one payout per block timestamp). A TWAP or oracle-based minimum output would cover that as well, at the cost of new state. On BNB Chain several blocks can share one timestamp, so the check is slightly stricter than "this block".

The pool address is derived the way PancakeSwap's router derives it (`PancakeLibrary.pairFor`, same init code hash), so the check always looks at the pool the swap will use.

**Verified with Foundry.** The patched source ([patch/src/MemeNation.sol](patch/src/MemeNation.sol)) is compiled with the on-chain token's exact settings (solc 0.8.15; the original source reproduces the deployed bytecode, so the patched runtime differs only by the fix) and etched over MemeNation at the fork block ([patch/runtime/](patch/runtime/0xef9a61e7a7c4d2249c740c4c0458c992598c4714.hex)). `vm.etch` replaces only the code, so balances, dividends and the payout list are preserved. [test/MemeNation_patch.sol](test/MemeNation_patch.sol) runs the Playground exploit ([test/2026-12-MemeNation.sol](test/2026-12-MemeNation.sol)) against both versions. From the registry root:

```bash
_shared/run_poc.sh 2026-12-MemeNation_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_forcedPayoutsPayTheAttacker` (control, original code) | PASS: MemeNation spends 0.590718323011710338 BNB; attacker keeps 0.345491803392314564 WBNB |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts; MemeNation spends 0 BNB; attacker gets 0 WBNB; SHIB pool reserves unchanged |
| `test_patched_forcedPayoutsAreSkipped` (same buy, 49 transfers and sell with its own WBNB instead of a loan) | PASS: MemeNation spends 0 BNB; 82.778502367143338343 WBNB becomes 82.640562345985844234 (a loss of 0.137940021157494109, the same as the round trip with no transfers at all) |
| `test_patched_payoutStillWorksAtUntouchedPrice` (functionality) | PASS: a transfer with the pool untouched pays out 0.014500213191473373 BNB of dividends as 1,967,576.188485312319761915 SHIB to 4 holders, the untouched pool's quote for that BNB to within 10 wei of rounding; a second transfer in the same block is skipped; the payout resumes in a later block (0.017807622778708961 BNB) |

The PoC's own `testExploit` and `testControlNoForcedPayout` still pass.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" lands on the new check in `_autoPayout()`, where the first forced payout returns without swapping.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-MemeNation_exp -vv
```

`testExploit` asserts MemeNation spends 0.590718323011710338 BNB and the attacker keeps 0.345491803392314564 WBNB, both equal to the on-chain attack tx. `testControlNoForcedPayout` runs the same WBNB→SHIB→WBNB round trip without the 49 forced payouts and asserts MemeNation spends nothing and the attacker ends down, isolating the forced dividend payout as the sole source of profit.
