# Float Protocol Hypervisor — Uniswap V3 spot-priced deposit/withdraw sandwich

> **Vulnerability classes:** vuln/defi/sandwich-attack · vuln/oracle/spot-price · vuln/oracle/missing-circuit-breaker

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Source test: [test/FloatProtocol_exp.sol](test/FloatProtocol_exp.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **10.706591043820923462 ETH** (~$28K) [output.txt](output.txt) |
| **Vulnerable contracts** | Hypervisor A [`0x85CBeD52…A70C`](https://etherscan.io/address/0x85CBeD523459b7f6F81C11e710DF969703a8A70C) · Hypervisor B [`0xc86B1e7F…1153`](https://etherscan.io/address/0xc86B1e7FA86834CaC1468937cdd53ba3cCbC1153) (Gamma/Visor-style) |
| **Deposit proxies** | UniProxy A [`0x38037294…a28`](https://etherscan.io/address/0x3803729416AA5207FE801C1C565B906F6f3f8a28) · UniProxy B [`0x7CF8431E…75f`](https://etherscan.io/address/0x7CF8431E086e1bcdC9524fd305f7D5d8622CD75f) |
| **Attacker EOA** | [`0xAEA29218262dc6b0904Ca077f6527C49dfd426D9`](https://etherscan.io/address/0xAEA29218262dc6b0904Ca077f6527C49dfd426D9) |
| **Attack contract** | [`0xb46655eb5b77de277063a75586d1883e951b6c54`](https://etherscan.io/address/0xb46655eb5b77de277063a75586d1883e951b6c54) |
| **Attack tx** | [`0x3d7549db65344da2a41067e17791b17fac16ec6b8e5132e82e243f6541de5cff`](https://etherscan.io/tx/0x3d7549db65344da2a41067e17791b17fac16ec6b8e5132e82e243f6541de5cff) (block **25,874,402**) |
| **Chain / block / date** | Ethereum / fork **25,874,401** / 2026-08-31 |
| **Bug class** | LP shares minted off live Uni V3 `slot0`; `withdraw` redeems a pro-rata slice of real tokens. Same-tx tick move turns deposit→withdraw into a drain. |

---

## TL;DR

Float's Hypervisor (Gamma/Visor concentrated-liquidity vault) prices LP shares off `getTotalAmounts()`, which values the Uni V3 position at the pool's **instantaneous** `slot0` — no TWAP, no deviation guard on the permissionless `deposit`/`withdraw` path (whitelist disabled). Two hypervisors share one pool, so one tick move prices both.

Inside a Morpho 1,000 WETH flash + a V2 flash-swap of 120,000 token0:

1. V3 dump **114,000 token0 → WETH** (skew `slot0` down).
2. Deposit (2000 / 200) into Hypervisor A and (4000 / 400) into B via DepositProxy; immediately withdraw those shares (mint at the skewed price).
3. V3 buy token0 with **250 WETH** (skew back up).
4. Single-sided token0 deposits (**395,035** and **394,911**) into A and B, then withdraw — redeeming a **WETH-richer** mix than deposited.
5. Repay the V2 flash-swap, dump leftover token0, settle surplus token0 into ~8.26 WETH via a second V2 swap, repay Morpho, unwrap to ETH.

Net **10.7066 ETH** to the attacker EOA.

---

## Background

Gamma/Visor Hypervisors wrap a Uni V3 position. Users `deposit(amount0, amount1, to)` through a UniProxy; shares are sized from `getTotalAmounts()`. `withdraw(shares, to, from)` burns shares for a proportional slice of the vault's real token0/token1.

token0 = `0xb050…7cb9` (Float pair token, 18 dp), token1 = WETH. Both hypervisors and both DepositProxies are source-verified; `deposit(uint256,uint256,address)` and `withdraw(uint256,address,address)` are the real 3-arg signatures.

This is the same *class* as Arrakis G-UNI (spot-priced mint/burn) on a different wrapper.

---

## The vulnerable code

Verified Hypervisor `getTotalAmounts()` (conceptual; Gamma public source):

```solidity
function getTotalAmounts() public view returns (uint256 total0, uint256 total1) {
    // reads pool.positions + pool.slot0() / currentTick
    // converts in-range liquidity at the INSTANTANEOUS sqrt price
    // plus idle balances sitting on the hypervisor
}
```

`deposit` mints `shares = f(amount0, amount1, getTotalAmounts(), totalSupply)` with **no TWAP**. `withdraw` pays `shares/totalSupply` of the **actual** token balances (and burned V3 liquidity), not of the tick that was used at mint.

Move the tick between those two public calls and the share is issued against a lie.

---

## Root cause

Mint is spot-priced; redeem is inventory-priced. An unprivileged caller with a flash loan:

- Pushes `slot0` so `getTotalAmounts()` over-states one side.
- Deposits at that valuation (cheap shares).
- Pushes `slot0` back.
- Withdraws a mix whose WETH leg exceeds what was deposited.

Two vaults on one pool double the surface: the same two swaps reprice A and B.

---

## Preconditions

- Deposit whitelist disabled (it was).
- Shared Uni V3 pool thin enough that 114k token0 / 250 WETH moves the tick across a useful range.
- Flash liquidity: 1,000 WETH (Morpho) + 120,000 token0 (V2 pair).

---

## Attack walkthrough

Exact amounts from [test/FloatProtocol_exp.sol](test/FloatProtocol_exp.sol):

| # | Call | Detail |
|---|---|---|
| 1 | Morpho `flashLoan(WETH, 1000e18)` | working capital |
| 2 | V2 `swap(120_000e18, 0, this, "run")` | token0 flash-swap |
| 3 | V3 `swap(..., true, 114_000e18, MIN_SQRT)` | dump token0, skew down |
| 4 | UniProxy A `deposit(2000e18, 200e18)` then Hyper A `withdraw(222.63e18)` | mint/redeem at skew |
| 5 | UniProxy B `deposit(4000e18, 400e18)` then Hyper B `withdraw(3703.21e18)` | same on B |
| 6 | V3 `swap(..., false, 250e18, MAX_SQRT)` | buy token0, skew up |
| 7 | A `deposit(395_035.55e18, 0)` / `withdraw(4298.63e18)` | single-sided extract |
| 8 | B `deposit(394_911.86e18, 0)` / `withdraw(11687.20e18)` | single-sided extract |
| 9 | Repay V2 120,361.08 token0; V3 dump leftover token0 | |
| 10 | V2 swap leftover token0 → 8.262 WETH; repay Morpho; unwrap | |

```
attacker ETH profit: 10.706591043820923462
[PASS] testExploit()
```

---

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant M as Morpho
    participant V2 as UniV2 pair
    participant V3 as UniV3 pool
    participant HA as Hypervisor A
    participant HB as Hypervisor B

    A->>M: flashLoan 1000 WETH
    A->>V2: flash-swap 120000 token0
    A->>V3: dump 114000 token0
    Note over V3: slot0 skewed down
    A->>HA: deposit 2000/200 then withdraw
    A->>HB: deposit 4000/400 then withdraw
    A->>V3: buy token0 with 250 WETH
    Note over V3: slot0 skewed up
    A->>HA: single-sided token0 deposit then withdraw
    A->>HB: single-sided token0 deposit then withdraw
    Note over HA,HB: WETH-richer mix out
    A->>V2: repay flash-swap
    A->>M: repay 1000 WETH
    Note over A: +10.7066 ETH
```

```mermaid
flowchart TD
    D["deposit() sizes shares from getTotalAmounts at live slot0"]
    W["withdraw() pays pro-rata real inventory"]
    S["Same-tx V3 swap moves slot0"]
    X["Shares minted expensive, redeemed rich"]
    D --> S --> W --> X
    style D fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style X fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. Price deposits and withdrawals off a **TWAP** (or a same-tx snapshot taken once).
2. **Deviation / max-tick-move guard** on `deposit`/`withdraw`, not only on rebalance.
3. **Same-tx lock**: newly minted shares cannot be withdrawn until a later block.
4. Re-enable the deposit whitelist or cap deposits vs pool depth.

---

## Fix

**Reject deposits when the pool's spot tick has left its 1-hour TWAP.** `deposit()` now calls a new internal `_checkPriceChange()` before it prices the deposit. The check reads the pool's 1-hour TWAP tick with `pool.observe` and reverts with `Price change Overflow` if the current `slot0` tick is more than 200 ticks (~2%) away from it. Storage layout, constructor and external interface are unchanged; the two new values are constants. `withdraw()` is not touched: it already pays a pro-rata slice of the real inventory.

```diff
             pool.burn(limitLower, limitUpper, 0);
         }
 
+        _checkPriceChange();
         uint160 sqrtPrice = TickMath.getSqrtRatioAtTick(currentTick());
         uint256 price = FullMath.mulDiv(uint256(sqrtPrice).mul(uint256(sqrtPrice)), PRECISION, 2**(96 * 2));
 
     // @return tick Uniswap pool's current price tick
     function currentTick() public view returns (int24 tick) {
         (, tick, , , , , ) = pool.slot0();
+    }
+
+    uint32 constant TWAP_INTERVAL = 3600; // 1 hour
+    int24 constant MAX_TWAP_DEVIATION = 200; // ticks, ~2%
+
+    // Revert if the spot tick that deposit() prices shares at has moved more than
+    // MAX_TWAP_DEVIATION ticks away from the pool's TWAP over TWAP_INTERVAL
+    function _checkPriceChange() internal view {
+        uint32[] memory secondsAgos = new uint32[](2);
+        secondsAgos[0] = TWAP_INTERVAL;
+        secondsAgos[1] = 0;
+        (int56[] memory tickCumulatives, ) = pool.observe(secondsAgos);
+        int24 twapTick = int24((tickCumulatives[1] - tickCumulatives[0]) / TWAP_INTERVAL);
+        int24 deviation = currentTick() - twapTick;
+        require(deviation <= MAX_TWAP_DEVIATION && deviation >= -MAX_TWAP_DEVIATION, "Price change Overflow");
     }
```

**Why it stops the exploit.** The attack only pays because shares are minted at a `slot0` price it moved itself a moment earlier. The 1-hour TWAP cannot be moved inside one transaction: a V3 pool records at most one observation per block, holding the tick from *before* that block's first swap. After the 114,000 token0 dump the spot tick is about -100718 while the TWAP is still -82336, a gap of roughly 18,400 ticks against a limit of 200. The first deposit (2,000 token0 + 200 WETH through DepositProxy A into Hypervisor A) reverts, and the revert unwinds the V2 flash-swap and the Morpho flash loan. The attacker gets 0 ETH instead of 10.7066 ETH. Hypervisor A keeps 5,194.07 token0 + 1.639 WETH and Hypervisor B keeps 38,307.98 token0 + 1.735 WETH; in the vulnerable run they are left with 190.23 token0 + 0.0011 WETH and 1,286.70 token0 + 0.178 WETH.

**Provenance.** No Float post-mortem, fix commit or fixed redeploy was found; the only public source is the [ExVul alert](https://x.com/exvulsec/status/2094361997311877399). The fix is the TWAP-deviation check that Gamma, which maintains this Hypervisor code base, runs on every deposit ([`ClearingV2.checkPriceChange` / `getSqrtTwapX96`](https://github.com/GammaStrategies/hypervisor/blob/master/contracts/ClearingV2.sol), 1-hour default interval). Here it sits in `Hypervisor.deposit()` itself, so it covers every route into the vault, and it compares ticks instead of prices (so a near-zero price cannot cause a division by zero). The 200-tick bound is our choice. Hypervisor B runs the same `deposit()` code and needs the same lines; the Playground's Patched mode etches only Hypervisor A, which is enough to stop this transaction. One correction to the Preconditions above: on-chain at block 25,874,401 both Hypervisors have `whitelisted = true`, with their DepositProxy on the list. The gate the attacker passed was the DepositProxy's `properDepositRatio()`: it clamps both ratios to [0.1, 10], and this pool's WETH/token0 ratio is far below 0.1, so any deposit mix (single-sided included) is accepted.

**Verified with Foundry.** Patched source: [patch/src/contracts/Hypervisor.sol](patch/src/contracts/Hypervisor.sol); test: [test/FloatProtocol_patch.sol](test/FloatProtocol_patch.sol). The test etches the builder's `patch/runtime/0x85cbed523459b7f6f81c11e710df969703a8a70c.hex`, the patched source compiled with the on-chain contract's exact compiler settings.

```bash
_shared/run_poc.sh 2026-08-FloatProtocol_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_attackerProfits` (control, original code) | PASS: attacker +10.706591 ETH; Hypervisor A 5,194.07 → 190.23 token0, 1.639 → 0.0011 WETH; Hypervisor B 38,307.98 → 1,286.70 token0, 1.735 → 0.178 WETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `Price change Overflow`; attacker +0 ETH; both Hypervisors' amounts and share supply unchanged |
| `test_patched_honestDepositAndWithdraw` (functionality) | PASS: 1,000 token0 + 0.3155 WETH through DepositProxy A mints 0.3975 shares, which redeem for 999.92 token0 + 0.3155 WETH |
| `test_patched_depositGuardedByTwapBand` (functionality) | PASS: after a 500 token0 swap (tick -82336 → -82467) a deposit still succeeds; after a 114,000 token0 dump it reverts with `Price change Overflow` |
| `testExploit` (original PoC, original code) | PASS: attacker ETH profit 10.706591043820923462 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" jumps to the `require` in `_checkPriceChange()` that rejects the first deposit, made at the skewed price.

---

## How to reproduce

```bash
_shared/run_poc.sh 2026-08-FloatProtocol_exp --mt testExploit -vvvvv
```

Expected: `[PASS] testExploit()` with `attacker ETH profit: 10.706591043820923462`.

---

*Reference: https://x.com/exvulsec/status/2094361997311877399*
