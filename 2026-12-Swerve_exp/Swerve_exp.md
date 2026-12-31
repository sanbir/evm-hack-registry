# Swerve — a StableSwap pool priced only from its own instantaneous balances is drained by a one-wei invariant press

> **Vulnerability classes:** vuln/defi/stableswap-invariant-manipulation · vuln/oracle/spot-price-as-oracle · vuln/defi/thin-liquidity-pool-drain
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks Ethereum mainnet at block 26,728,077 (the parent of the attack block) and `[PASS] testExploit`.

---

## Key info

| | |
|---|---|
| **Loss** | **~60,314 stablecoin units** drained from the Swerve swUSD pool — DAI **18,066.693338**, USDC **18,325.299122**, USDT **23,811.738209**, TUSD **110.700000**; the attacker nets **~37.75 ETH** (on-chain net 37.750098754125521179 ETH). The per-coin drains equal the on-chain transfers to the wei. |
| **Vulnerable contract** | Swerve swUSD StableSwap pool [`0x329239599afB305DA0A2eC69c58F8a6697F9F88d`](https://etherscan.io/address/0x329239599afb305da0a2ec69c58f8a6697f9f88d) (Curve y-pool fork, `A=100`) — `exchange` / `add_liquidity` / `remove_liquidity_imbalance` price every operation from `self.balances` through `get_D`, with no oracle, TWAP or deviation bound |
| **Victim / Pool** | The same Swerve swUSD pool [`0x329239599afB305DA0A2eC69c58F8a6697F9F88d`](https://etherscan.io/address/0x329239599afb305da0a2ec69c58f8a6697f9f88d), holding DAI/USDC/USDT/TUSD — abandoned down to ~301K total reserves (DAI 69,717 / USDC 69,976 / USDT 75,462 / TUSD 86,039 at the parent block), which is what made the attack economical |
| **Attacker** | [`0xb929c7215c0ec8ebad5fbf73b1da63bccfff1896`](https://etherscan.io/address/0xb929c7215c0ec8ebad5fbf73b1da63bccfff1896) · attack contract [`0x206e3Aa2BB8B340401FF3Dd9d030b3727225CA37`](https://etherscan.io/address/0x206e3aa2bb8b340401ff3dd9d030b3727225ca37) |
| **Attack tx** | [`0xe5f97a904ff73b805630692cf409c3f0f1029840479f2f866761c067fe1d6fb5`](https://etherscan.io/tx/0xe5f97a904ff73b805630692cf409c3f0f1029840479f2f866761c067fe1d6fb5) |
| **Chain / block / date** | Ethereum mainnet / fork block **26,728,077** (parent of the attack block) / 2026-12-28 |

## TL;DR

The Swerve swUSD pool is a Curve y-pool fork that prices every `exchange`, `add_liquidity` and `remove_liquidity_imbalance` purely from its own instantaneous `self.balances` through the StableSwap invariant solver `get_D` — no oracle, no TWAP, no deviation bound. Inside `get_D` the running term `D_P = D_P * D / (_x * N_COINS + 1)` keeps shrinking only while every coin balance `_x` is healthy; once one coin's `xp` is pressed down toward **1 wei**, that divisor collapses to ~`1`, the term stops shrinking and degenerates toward `D_P * D`, and the invariant `D` the pool computes for itself is distorted.

The pool had been abandoned to a thin ~301K of reserves, so the press was cheap. Using layered flash loans to gather four-coin capital (SparkLend DAI 46M + USDT 12M, a nested Uniswap V3 USDC/USDT flash of USDC 7M + USDT 14M, and a nested Aave V2 flash of TUSD 123k), the attacker fires **37 exchanges** that push coin 1 (USDC) out of the pool until its balance is ~1 wei. Against that degenerate `D`, `add_liquidity([0, 7,000,000 USDC, 0, 0])` mints an outsized LP amount (minted as `token_supply * (D2 - D0) / D0`), and `remove_liquidity_imbalance` then pulls the imbalanced four-coin set back out — netting more value than was supplied. The flash legs are repaid (Aave premium 0.09% = 110.7 TUSD, Uniswap V3 fee 700 USDC / 1,400 USDT, Spark premium 0), and the stablecoin profit is consolidated to USDC through the Curve 3pool, swapped to WETH, and unwrapped to ~37.75 ETH. The entry is fully permissionless: public flash loans plus the pool's own public functions, with the pool's own on-chain balances as the only manipulated input.

## The call

The pool is its own price oracle. `get_D` solves the StableSwap invariant from the live balances, and the one divisor that is supposed to keep a dust balance bounded is exactly what degenerates at ~1 wei:

```python
# Swerve swUSD pool (Curve y-pool fork) — get_D(), the StableSwap invariant solver
def get_D(xp: uint256[N_COINS]) -> uint256:
    S: uint256 = 0
    for _x in xp:
        S += _x
    if S == 0:
        return 0
    D: uint256 = S
    Ann: uint256 = A * N_COINS                       # A = 100
    for _i in range(255):
        D_P: uint256 = D
        for _x in xp:
            D_P = D_P * D / (_x * N_COINS + 1)        # @> at _x ~= 1 wei this divisor collapses to ~1; D_P stops shrinking
        D = (Ann * S + D_P * N_COINS) * D / ((Ann - 1) * D + (N_COINS + 1) * D_P)
        # ... convergence check ...
    return D                                          # @> D is derived ONLY from the pool's own live balances — no oracle, no bound
```

Every value-moving entry prices itself off that same self-referential `D`, so a caller who first presses one coin to dust controls the invariant the next calls read:

```python
def exchange(i, j, dx, min_dy):
    xp = self._xp()                                   # @> xp == self.balances * rates: the pool's instantaneous state
    y = self.get_y(i, j, xp[i] + dx * rates[i] / PRECISION, xp)
    dy = xp[j] - y - 1                                # 37 of these drive coin 1 (USDC) toward ~1 wei

def add_liquidity(amounts, min_mint_amount):
    D0 = self.get_D(self._xp())                       # before
    # ... credit amounts to self.balances ...
    D1 = self.get_D(self._xp())                       # @> computed against the DEGENERATE invariant
    mint = token_supply * (D1 - D0) / D0              # @> outsized LP minted off the distorted D
```

With USDC at ~1 wei, `add_liquidity([0, 7,000,000 USDC, 0, 0])` mints far more LP than the deposit is worth, and `remove_liquidity_imbalance` redeems it for an imbalanced four-coin basket worth more than was put in.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant SP as SparkLend
    participant U3 as UniswapV3
    participant AV as AaveV2
    participant SW as Swerve swUSD pool
    participant C3 as Curve 3pool
    participant R as UniV3 Router
    A->>SP: flash loan DAI 46M + USDT 12M
    SP-->>A: executeOperation
    A->>U3: flash USDC 7M + USDT 14M
    U3-->>A: uniswapV3FlashCallback
    A->>AV: flash TUSD 123k
    AV-->>A: executeOperation -> _runCore()
    loop 37 exchanges
        A->>SW: exchange, press coin 1 (USDC) toward ~1 wei
    end
    A->>SW: add_liquidity 7M USDC -> outsized LP (degenerate D)
    A->>SW: remove_liquidity_imbalance -> pull 4-coin set back out
    A->>AV: repay TUSD + 0.09% premium
    A->>U3: repay USDC + USDT fees
    A->>SP: repay DAI + USDT
    A->>C3: consolidate DAI/USDT -> USDC
    A->>R: USDC -> WETH -> withdraw to ~37.75 ETH
```

## Fix

**Revert any swap that lowers the pool's invariant.** The pool contract, `YPoolDelegator`, now handles `exchange` and `exchange_underlying` itself instead of leaving them to its fallback: it reads `get_virtual_price()` (the invariant `D` per LP token), delegates the swap to the same pool logic as before, and reverts if the virtual price is lower afterwards. Storage, the constructor and the external interface are unchanged (the two selectors were already served by the fallback).

```diff
             }
         }
     }
+
+    // Fix: a swap may not lower the pool's invariant D. The delegated exchange code stores the
+    // bought coin's balance rounded down to a whole token unit; at a dust balance that unit is
+    // most of D, and the next add_liquidity is minted LP against the deflated D.
+    function exchange(int128, int128, uint256, uint256) external {
+        _swapKeepingInvariant();
+    }
+
+    function exchange_underlying(int128, int128, uint256, uint256) external {
+        _swapKeepingInvariant();
+    }
+
+    function _swapKeepingInvariant() internal {
+        uint256 priceBefore = _virtualPrice();
+        (bool ok, ) = address(0xA5407eAE9Ba41422680e2e00537571bcC53efBfD).delegatecall(msg.data);
+        require(ok);
+        require(_virtualPrice() >= priceBefore, "swap lowers the invariant");
+    }
+
+    // get_virtual_price() = D * 1e18 / LP supply, answered by the delegated pool code
+    function _virtualPrice() internal view returns (uint256 price) {
+        (bool ok, bytes memory ret) = address(this).staticcall(abi.encodeWithSignature("get_virtual_price()"));
+        require(ok && ret.length == 32);
+        price = abi.decode(ret, (uint256));
+    }
 }
```

**Why it stops the exploit.** Replaying the transaction shows where the pool loses value. The delegated swap code stores the bought coin's balance as `(y + fee) * PRECISION / rates[j]`, rounded down to a whole token unit. USDC has 6 decimals, so once the swaps have pressed it to a few thousand units, the dropped fraction is worth more than the swap fee and every further swap lowers `D`: from 302,844 before the 24th swap to 236,033 after the 37th (22% less), while the LP supply stays at 281,176. `add_liquidity` then mints 64,022,191.63 LP against that deflated `D`, and `remove_liquidity_imbalance` withdraws against it, which leaves the old LPs with a virtual price of 0.8565 instead of 1.0712. With the check, the first 23 swaps pass (their fees raise the virtual price from 1.071158 to 1.077062). The 24th, 1,251,801 DAI for 0.001451 USDC, would lower it to 1.077045, so it reverts with `swap lowers the invariant`. The flash loans unwind, no LP is minted, the pool keeps all four coins, and the attacker ends with 0 ETH instead of 37.75.

**Provenance.** Derived; there is no protocol fix. Swerve is defunct and has published nothing, and the public coverage (alerts by SlowMist and ExVul) describes flash-loaned reserve manipulation and outsized shares without a code-level cause. The cause given here comes from replaying the 37 swaps through the verified pool logic (Curve's sUSD swap contract [`0xA5407eAE9Ba41422680e2e00537571bcC53efBfD`](https://etherscan.io/address/0xa5407eae9ba41422680e2e00537571bcc53efbfd#code), Vyper 0.1.0b17, which the pool delegatecalls) in an integer model that matches every swap output and the LP mint to the wei. It corrects the sections above on one point: the `+ 1` in `get_D`'s divisor is not what fails. USDC's scaled balance is `1e12` at its lowest, and the model mints the same LP amount without the `+ 1`. What fails is the rounding of the stored balance: with it rounded in the pool's favour, `D` never falls and the attack's withdrawal needs more LP than was minted. Curve changed that rounding at the source in its later pools ([3pool](https://github.com/curvefi/curve-contract/blob/master/contracts/pools/3pool/StableSwap3Pool.vy#L475-L478): `self.balances[j] = old_balances[j] - dy - dy_admin_fee`). That logic contract belongs to Curve and also serves Curve's own sUSD pool, so the fix here is in Swerve's own contract and enforces the property the rounding broke. One side effect, by the same model at the fork-block balances: a swap into USDC or USDT worth less than about half a cent, whose fee is smaller than the one-unit rounding, now reverts instead of costing the LPs.

**Verified with Foundry.** The patched source ([patch/src/YPoolDelegator.sol](patch/src/YPoolDelegator.sol)) is compiled with the on-chain contract's exact settings (solc 0.6.10; the original source reproduces the deployed bytecode, so the patched runtime differs only by the fix) and etched over the pool at the fork block ([patch/runtime/](patch/runtime/0x329239599afb305da0a2ec69c58f8a6697f9f88d.hex)). `vm.etch` replaces only the code, so the pool's storage is preserved. [test/Swerve_patch.sol](test/Swerve_patch.sol) runs the Playground exploit against both versions:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-Swerve_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPool` (control, original code) | PASS: the pool loses 18,066.693338 DAI, 18,325.299122 USDC, 23,811.738209 USDT and 110.7 TUSD; the attacker nets 37.750098754125521179 ETH; virtual price 1.071158 → 0.856452 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `swap lowers the invariant`; pool balances, LP supply and virtual price unchanged; the attacker has 0 ETH |
| `test_patched_swapsAndLiquidityStillWork` (functionality) | PASS: 1,000 DAI → 999.585171 USDC and 5,000 USDT → 4,991.541907 DAI, the same outputs as the original code; a 10,000 DAI deposit mints 9,341.657727 LP and withdraws again |
| `testExploit` (the original PoC, unchanged) | PASS |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" lands on the `require` in `YPoolDelegator.sol` at the moment the 24th swap's second virtual-price reading comes back lower than the first.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-Swerve_exp -vv
```

`testExploit` layers the SparkLend, Uniswap V3 and Aave V2 flash loans, runs the 37-exchange press plus the `add_liquidity` / `remove_liquidity_imbalance` round trip against the live Swerve pool, repays every leg, and consolidates the profit to ETH. It asserts the exact per-coin loss the pool took — **18,066.693338 DAI**, **18,325.299122 USDC**, **23,811.738209 USDT** and **110.700000 TUSD** — and asserts the attacker's balance ends at or above the on-chain net of **37.750098754125521179 ETH**.
