# Dumont: a spot MONT quote inflates player rewards

> **Vulnerability classes:** `vuln/oracle/spot-price` · `vuln/logic/reward-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/38016-h-02-mont-price-can-be-manipulated-to-earn-more-rewards-pash.md -->
<!-- date: 2024-09 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A 10 USDT house fee pays 800 MONT instead of 8 |
| **Vulnerable contract** | `MontRewardManager.transferPlayerRewards` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Local synthetic · 2024-09 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Reward divides by a Uniswap spot quote |

## TL;DR

`getMontPrice` is `quoteExactInputSingle` on the current pool. `transferPlayerRewards` pays `((houseFee * 1e18 * 8) / 10) / price`. Selling 9000 MONT moves the spot quote from 1e6 to 1e4. A 10 USDT house fee then pays 800 MONT instead of 8. The player buys the MONT back. The spot quote is 1e6 again and the player holds 9800 MONT.

## The vulnerable code

```solidity
function transferPlayerRewards(address player, uint256 houseFee) external {
    uint256 price = getMontPrice();
    uint256 reward = ((houseFee * 1e18 * 8) / 10) / price;
    mont.transfer(player, reward);
}
```

`getMontPrice` reads the pool's spot reserves. A TWAP or a fixed oracle is the report's recommendation.

## Root cause

The reward denominator is a same-block pool quote. The player can move that quote before the reward is paid and trade back after.

## Preconditions

- The pool quotes 1 MONT at 1e6 before the sale.
- The player can sell 9000 MONT into that pool and buy it back.
- A 10 USDT house fee is converted to MONT at the depressed quote.

## Attack walkthrough

1. The spot quote is 1e6, so a fair reward on 10 USDT is 8 MONT.
2. The player sells 9000 MONT and the quote falls to 1e4.
3. The manager pays 800 MONT.
4. The player buys the sold MONT back. The quote is 1e6 again and the player holds 9800 MONT.

## Diagrams

```mermaid
flowchart TD
    A["Spot quote is 1e6"] --> B["Player sells 9000 MONT"]
    B --> C["Quote falls to 1e4"]
    C --> D["10 USDT house fee pays 800 MONT"]
    D --> E["Player buys back and holds 9800 MONT"]
```

## Impact

Rewards denominated in MONT are inflated by the same trade that moves the quote. This run pays 800 MONT instead of 8 and leaves the player with 9800 MONT.

## Fix

**Price MONT rewards with the pool's TWAP, not the spot quote.** The pool gets a minimal
Uniswap-style TWAP oracle: each trade first adds the price that held before it, times the seconds
it held, to an accumulator, and `consult` returns the average over a 30-minute fixed window.
`transferPlayerRewards` reads `pool.consult(1 ether)` instead of `quoteExactInputSingle`. The new
pool state is appended after the existing variables; `quoteExactInputSingle` stays a spot quote,
as the real Uniswap Quoter is, and no other interface changes.

```diff
     constructor(Erc20 mont_, Erc20 usdt_) {
         mont = mont_;
         usdt = usdt_;
         montReserve = 1000 ether;
         usdtReserve = 1000e6;
+        _startOracle(); // FIX: the pool's price history starts at creation, at the initial reserves
     }
 
-    function sellMont(uint256 montIn) external returns (uint256 usdtOut) {
+    function sellMont(uint256 montIn) external observed returns (uint256 usdtOut) {
 
-    function buyMont(uint256 usdtIn) external returns (uint256 montOut) {
+    function buyMont(uint256 usdtIn) external observed returns (uint256 montOut) {
 
+    uint256 public constant TWAP_PERIOD = 30 minutes;
+    uint256 public priceCumulative; // USDT quote for 1 MONT, summed per second up to lastObserved
+    uint256 public lastObserved;
+    uint256 public twapCumulativeLast; // priceCumulative at the start of the current window
+    uint256 public twapTimestampLast;
+    uint256 public twapPrice; // average over the last completed window
+
+    modifier observed() {
+        priceCumulative = cumulativeNow(); // the pre-trade spot, weighted by the seconds it held
+        lastObserved = block.timestamp;
+        if (block.timestamp - twapTimestampLast >= TWAP_PERIOD) {
+            twapPrice = (priceCumulative - twapCumulativeLast) / (block.timestamp - twapTimestampLast);
+            twapCumulativeLast = priceCumulative;
+            twapTimestampLast = block.timestamp;
+        }
+        _;
+    }
+
+    function _startOracle() internal {
+        lastObserved = block.timestamp;
+        twapTimestampLast = block.timestamp;
+        twapPrice = usdtReserve * 1 ether / montReserve;
+    }
+
+    function cumulativeNow() public view returns (uint256) {
+        return priceCumulative + (usdtReserve * 1 ether / montReserve) * (block.timestamp - lastObserved);
+    }
+
+    /// USDT for amountIn MONT at the time-weighted average price, not the spot reserves.
+    function consult(uint256 amountIn) external view returns (uint256 price) {
+        uint256 elapsed = block.timestamp - twapTimestampLast;
+        uint256 avg = elapsed >= TWAP_PERIOD ? (cumulativeNow() - twapCumulativeLast) / elapsed : twapPrice;
+        price = avg * amountIn / 1 ether; // FIX: same-block trades carry zero weight in avg
+    }
 
     function transferPlayerRewards(address player, uint256 houseFee) external returns (uint256 reward) {
-        uint256 price = pool.quoteExactInputSingle(address(mont), address(0), 3000, 1 ether, 0);
+        uint256 price = pool.consult(1 ether); // FIX: TWAP of the pool, not the spot quote
```

**Why it stops the exploit.** The attack needs the reward price read right after the 9000 MONT
dump, when the spot quote is 1e4. The dump still moves the spot quote to 1e4, but it happened in
the same block, so it has been in effect for zero seconds and adds nothing to the average:
`consult` returns 1e6 and the 10 USDT house fee pays the fair 8 MONT, not 800. The exploit's check
that it got 800 MONT (`require(mgr.lastReward() == 800 ether, "inflated reward")`) reverts and the
whole run is rolled back: the manager keeps its 800 MONT and the player its 9000. A price move
that lasts a full window does reach the rewards.

**Provenance.** Pashov's recommendation (H-02): use an oracle or TWAP to get the price of MONT.
The report lists a fixes review commit (`dumontgg/dumont-contract-v1` 8bb7d87), but the
repository is not public, so the shipped change could not be inspected. The PoC's pool has no
price history, so the patch adds the smallest Uniswap V2-style accumulator that gives one: a
modifier on the two swap functions, a fixed 30-minute window, and an oracle that starts at the
pool's initial reserves. In production the manager would read the real pool's observations
(for example Uniswap V3 `OracleLibrary.consult`) or an external oracle.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/38016-h-02-mont-price-can-be-manipulated-to-earn-more-rewards-pash.sol](patch/src/test/38016-h-02-mont-price-can-be-manipulated-to-earn-more-rewards-pash.sol);
[test/38016-h-02-mont-price-can-be-manipulated-to-earn-more-rewards-pash_patch.sol](test/38016-h-02-mont-price-can-be-manipulated-to-earn-more-rewards-pash_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_spot_crash_pays_800_mont` (control, original code) | PASS: reward 800 MONT, player ends with 9800 MONT |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `inflated reward`; manager keeps 800 MONT, player 9000; after the same dump the spot quote is 1e4, the TWAP 1e6 and the reward 8 MONT |
| `test_patched_rewardsFollowSustainedPrice` (functionality) | PASS: reward 8 MONT at 1e6 and claim pays it; after a sale to 0.25e6 the TWAP stays 1e6 in the same block and inside the window, then reads 0.25e6 after an hour and the reward is 32 MONT |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on `consult`, which returns the
1e6 average while the spot quote is 1e4.

## How to reproduce

```bash
cd 38016-h-02-mont-price-can-be-manipulated-to-earn-more-rewards-pash_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/38016-h-02-mont-price-can-be-manipulated-to-earn-more-rewards-pash.md
- Pashov review: https://github.com/pashov/audits/blob/master/team/md/Dumont-security-review.md
