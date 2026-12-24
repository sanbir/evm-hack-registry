# Nerve Bridge (MetaSwap) Exploit — One Swap Function Forgets the LP Token's Value, So Each Round Trip Makes a Profit

> **Vulnerability classes:** vuln/logic/price-calculation · vuln/logic/inconsistent-calculation · vuln/defi/invariant-violation

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many
> unrelated PoCs that fail to whole-compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [contracts_meta_MetaSwapUtils.sol](sources/MetaSwap_d0fBF0/contracts_meta_MetaSwapUtils.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **~39,052 BUSD** net profit per attack run (flash-loaned, so ~100% margin); the real-world Nerve incident drained ~$8M across the affected pools |
| **Vulnerable contract** | `MetaSwapUtils` library at `0x91d1dB…4E65` (function `_calculateSwap`), used by `MetaSwap` — [`0xd0fBF0A224563D5fFc8A57e4fdA6Ae080EbCf3D3`](https://bscscan.com/address/0xd0fBF0A224563D5fFc8A57e4fdA6Ae080EbCf3D3#code) (logic at `0xf642f2A626a8b732619606C493aBFc2433dd2D35`) |
| **Victim pool** | `MetaSwap` fUSD/nerve3LP pool + its base `nerve3pool` [`0x1B3771a66ee31180906972580adE9b81AFc5fCDc`](https://bscscan.com/address/0x1B3771a66ee31180906972580adE9b81AFc5fCDc#code) |
| **Tokens** | meta token0 = **fUSD** `0x049d68029688eAbF473097a2fC38ef61633A3C7A` (6 dec); token1 = **nerve3LP** `0xf2511b5E4FB0e5E2d123004b672BA14850478C14` (18 dec, base-pool LP); base underlying = **BUSD** `0xe9e7CEA3DedcA5984780Bafc599bD69ADd087D56` |
| **Flash-loan source** | ForTube / BSC Vault — `0x0cEA0832e9cdBb5D476040D58Ea07ecfbeBB7672` (50,000 BUSD, fee 40 BUSD) |
| **BUSD↔fUSD on-ramp** | Ellipsis fUSD Vyper pool `0x556ea0b4c06D043806859c9490072FaadC104b63` |
| **Attacker** | Single attacker contract executes the whole flash-loan round trip atomically; PoC runs from the Foundry test EOA `0x7FA9385bE102ac3EAc297483Dd6233D62b3e1496` |
| **Attack tx** | `0xea95925eb0438e04d0d81dc270a99ca9fa18b94ca8c6e34272fc9e09266fcf1d` |
| **Chain / block / date** | BSC / fork **12,653,565** / December 2021 |
| **Compiler** | MetaSwap/Swap/LPToken: Solidity **0.6.12** (optimizer, 10000 runs); base curve pool: Vyper 0.2.11 |
| **Bug class** | Two functions of the same pool value the same token differently: `swap()` pays LP tokens 1:1, `swapUnderlying()` uses their real value |

> Reference: BlockSec — *"The analysis of Nerve Bridge security incident"*
> https://blocksecteam.medium.com/the-analysis-of-nerve-bridge-security-incident-ead361a21025

---

## TL;DR

Nerve's pool trades the stablecoin fUSD against nerve3LP. nerve3LP is a share of another pool, and one nerve3LP is worth
a bit more than one dollar: **$1.002986**. This number is called the *virtual price*. The function `swapUnderlying()` uses
it. The function `swap()` **forgets it**: it calculates how many dollars the trader should get, and then pays the same
number of LP tokens. Each LP token is worth more than a dollar, so the trader gets about 0.3% too much. The attacker
bought with one function and sold with the other, seven times.

1. The attacker borrows 50,000 BUSD and changes them to 51,192.78 fUSD ([output.txt:1592](output.txt),
   [output.txt:1687](output.txt)).
2. `swap()`: they pay 51,192.78 fUSD and get 37,061.85 nerve3LP ([output.txt:1722](output.txt)). The payment is about 0.3%
   too high.
3. They exchange the LP tokens for 37,174.21 BUSD at the base pool ([output.txt:1795](output.txt)).
4. `swapUnderlying()`: they sell the BUSD for **53,088.99 fUSD** ([output.txt:1898](output.txt)). This is 1,896 fUSD more
   than at the start.
5. They repeat this seven times. Each round takes fUSD out of the pool, so the price of fUSD rises and the next profit is
   larger. At the end they have **140,274.69 fUSD** ([output.txt:3158](output.txt)).
6. They change them to 89,092.28 BUSD ([output.txt:3221](output.txt)), repay 50,040 BUSD and keep **39,052.28 BUSD**.

---

## Background — Saddle/Nerve MetaSwap and the virtual-price cache

There are two pools:

- **The base pool** (`nerve3pool`) holds BUSD, USDT and USDC. People who put money in get nerve3LP tokens. Trading fees stay
  in the pool, so one nerve3LP is worth slightly more every day. The exact value is the **virtual price**. At the time of
  the attack it was 1.002986.
- **The metapool** (`MetaSwap`) trades fUSD against nerve3LP.

The metapool's formula works with dollar values, not with numbers of tokens. So LP tokens must be converted **twice**:

| Direction | Conversion |
|---|---|
| LP tokens go into the formula | multiply by the virtual price |
| The result of the formula is paid in LP tokens | **divide by the virtual price** |

The metapool saves the virtual price for up to ten minutes to use less gas.

---

## The vulnerable code

### 1. `_calculateSwap()` converts the balances but not the trade

```solidity
uint256[] memory xp = _xp(self, baseVirtualPrice);     // balances: converted to dollars, correct
...
uint256 x = dx.mul(self.tokenPrecisionMultipliers[tokenIndexFrom]).add(xp[tokenIndexFrom]); // ⚠️ LP in: not multiplied
uint256 y = getY(getAPrecise(self), tokenIndexFrom, tokenIndexTo, x, xp);
dy = xp[tokenIndexTo].sub(y).sub(1);                   // dollars
dyFee = dy.mul(self.swapFee).div(FEE_DENOMINATOR);
dy = dy.sub(dyFee).div(self.tokenPrecisionMultipliers[tokenIndexTo]);  // ⚠️ LP out: not divided
```
([MetaSwapUtils.sol:648-671](sources/MetaSwap_d0fBF0/contracts_meta_MetaSwapUtils.sol#L648-L671))

`dy` is a dollar value. If the trader buys LP tokens, the function pays this number of LP tokens.

### 2. `swapUnderlying()` does it correctly

```solidity
v.x = v.dx
    .mul(v.baseVirtualPrice)
    .div(BASE_VIRTUAL_PRICE_PRECISION)
    .add(xp[baseLPTokenIndex]);
```
([MetaSwapUtils.sol:930-1086](sources/MetaSwap_d0fBF0/contracts_meta_MetaSwapUtils.sol#L930-L1086))

---

## Root cause

**The same pool has two prices for the same token.** `swap()` sells an LP token for one dollar of value.
`swapUnderlying()` buys it for 1.002986 dollars. Anyone can buy at the first price and sell at the second.

A difference of 0.3% looks small. But the pool also loses balance in each round: fUSD goes out and LP tokens come in. The
less fUSD the pool has, the more its price moves. This makes the error larger: 1,896 fUSD in the first round, 54,142 fUSD
in the last.

Saddle, the project that Nerve copied, had the same bug and corrected it with the same two conversions that the Fix
section adds. The attack on Synapse, another copy, had happened nine days before.

### What is not the cause

- **The saved virtual price.** An older version of this page blamed the ten-minute cache. The saved value was
  1.002986474004**989** and the live value was 1.002986474005**025**. The difference is far too small. In the Fix section
  the cache stays as it is, and the attack fails.
- **The base pool.** It paid the correct amount for the LP tokens.
- **The flash loan.** Someone with 50,000 BUSD of their own could do the same.

---

## Preconditions

- The virtual price is above 1. This is always true for a pool that has earned fees.
- The metapool holds enough fUSD to take: it had 160,453 fUSD.
- A way to change BUSD to fUSD and back. Ellipsis has such a pool.

---

## Step-by-step attack walkthrough (on-chain numbers from the trace)

1. **Borrow 50,000 BUSD** from ForTube. The fee is 40 BUSD ([output.txt:1592](output.txt)).
2. **Buy fUSD** on Ellipsis: 51,192.78 fUSD ([output.txt:1687](output.txt)).
3. **Repeat seven times**: `swap()` → `removeLiquidityOneToken()` → `swapUnderlying()`.
4. **Sell the fUSD** on Ellipsis for 89,092.28 BUSD ([output.txt:3221](output.txt)).
5. **Repay** 50,040 BUSD ([output.txt:3227](output.txt)).

### Ground-truth ledger — the 7 round-trip loops

| # | fUSD in (swap) | nerve3LP out | BUSD out (removeLiq) | fUSD out (swapUnderlying) | Net fUSD this loop |
|--:|--------------:|-------------:|---------------------:|--------------------------:|-------------------:|
| 1 | 51,192.778296 | 37,061.85417 | 37,174.205332 | 53,088.985734 | **+1,896.207** |
| 2 | 53,088.985734 | 37,133.96529 | 37,246.534460 | 55,545.473752 | **+2,456.488** |
| 3 | 55,545.473752 | 37,206.61748 | 37,319.406291 | 58,873.780156 | **+3,328.306** |
| 4 | 58,873.780156 | 37,279.77789 | 37,392.787878 | 63,680.429636 | **+4,806.649** |
| 5 | 63,680.429636 | 37,353.40965 | 37,466.642229 | 71,352.160607 | **+7,671.731** |
| 6 | 71,352.160607 | 37,427.47218 | 37,540.928656 | 86,133.145879 | **+14,780.985** |
| 7 | 86,133.145879 | 37,501.92199 | 37,615.603537 | 140,274.691208 | **+54,141.545** |

Round 1 is in [output.txt:1702-1898](output.txt), round 2 in [output.txt:1915-2108](output.txt).

### Profit/loss accounting (BUSD)

| Item | Amount (BUSD) |
|---|---:|
| Flash-loaned in | 50,000.00 |
| Flash-loan fee owed | 40.00 |
| fUSD held after loops (140,274.69 fUSD) → BUSD via Ellipsis | **89,092.28** |
| Repaid to ForTube | −50,040.00 |
| **Net profit** | **+39,052.28 BUSD** |

The liquidity providers of the metapool pay for this. Their pool had 160,453 fUSD before the attack and 70,948 after it.

---

## Diagrams

### Sequence of one round-trip loop (×7)

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant M as Metapool
    participant B as Base pool

    A->>M: swap(): pay 51,192.78 fUSD
    rect rgb(255,235,238)
    Note over M: result in dollars,<br/>paid 1:1 in LP tokens
    M-->>A: 37,061.85 nerve3LP
    end
    A->>B: redeem the LP tokens
    B-->>A: 37,174.21 BUSD
    A->>M: swapUnderlying(): pay the BUSD
    M->>B: deposit the BUSD, get LP tokens
    Note over M: LP tokens valued at 1.002986
    M-->>A: 53,088.99 fUSD
```

### Two functions, two prices

```mermaid
flowchart TD
    L["1 nerve3LP<br/>real value: $1.002986"]
    L --> S["swap() sells it<br/>for $1.000000"]
    L --> U["swapUnderlying() buys it<br/>for $1.002986"]
    S --> P["Buy here, sell there:<br/>profit in every round"]
    U --> P

    style S fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style U fill:#c8e6c9,stroke:#2e7d32
    style P fill:#fff3e0,stroke:#ef6c00
```

### Profit of each round

```mermaid
flowchart LR
    A["Round 1<br/>+1,896 fUSD"] --> B["Round 3<br/>+3,328"] --> C["Round 5<br/>+7,672"] --> D["Round 7<br/>+54,142"]

    style A fill:#e3f2fd,stroke:#1565c0
    style C fill:#fff3e0,stroke:#ef6c00
    style D fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Remediation

1. **Convert LP tokens in both directions in `_calculateSwap()`.** Multiply by the virtual price when they come in, divide
   when they go out. The Fix section does this.
2. **Use one function for the calculation.** `swap()` and `swapUnderlying()` did the same thing in two places, and only one
   was correct.
3. **Test round trips.** Buy and sell back through every pair of functions. The trader must never have more than before.
4. **Follow the project that you copied.** When Saddle corrected a bug, Nerve needed the same change.
5. **Check the pool's total value after each swap.** Only fees may change it, and only upwards.

---

## Fix

**Apply the base pool's virtual price to LP amounts in `MetaSwapUtils._calculateSwap`.** When the
base-pool LP token (nerve3LP, index 1) is the token sold, `_calculateSwap` now scales `dx` up by
`baseVirtualPrice` before adding it to the curve balances; when it is the token bought, it scales
`dy` down by `baseVirtualPrice` before the fee is taken. Nothing else changes: the 10-minute
`baseVirtualPrice` cache, the library's other functions, the MetaSwap contracts' storage and the
external interface are untouched. This is the fix Saddle, whose metapool code Nerve forked,
shipped for the same bug ([saddle-contract commit 716d2de, PR #469](https://github.com/saddle-finance/saddle-contract/commit/716d2de67e538fe590c8d1993ce1b08c172e1b5a)).

```diff
         require(
             tokenIndexFrom < xp.length && tokenIndexTo < xp.length,
             "Token index out of range"
         );
-        uint256 x =
-            dx.mul(self.tokenPrecisionMultipliers[tokenIndexFrom]).add(
-                xp[tokenIndexFrom]
-            );
+        uint256 baseLPTokenIndex = xp.length.sub(1);
+
+        uint256 x = dx.mul(self.tokenPrecisionMultipliers[tokenIndexFrom]);
+        if (tokenIndexFrom == baseLPTokenIndex) {
+            // When swapping from a base Swap token, scale up dx by its virtual price
+            x = x.mul(baseVirtualPrice).div(BASE_VIRTUAL_PRICE_PRECISION);
+        }
+        x = x.add(xp[tokenIndexFrom]);
+
         uint256 y =
             getY(getAPrecise(self), tokenIndexFrom, tokenIndexTo, x, xp);
         dy = xp[tokenIndexTo].sub(y).sub(1);
+
+        if (tokenIndexTo == baseLPTokenIndex) {
+            // When swapping to a base Swap token, scale down dy by its virtual price
+            dy = dy.mul(BASE_VIRTUAL_PRICE_PRECISION).div(baseVirtualPrice);
+        }
+
         dyFee = dy.mul(self.swapFee).div(FEE_DENOMINATOR);
-        dy = dy.sub(dyFee).div(self.tokenPrecisionMultipliers[tokenIndexTo]);
+        dy = dy.sub(dyFee);
+
+        dy = dy.div(self.tokenPrecisionMultipliers[tokenIndexTo]);
     }
```

**Why it stops the exploit.** `_xp` values the LP balance at the base pool's virtual price
(1.002986 at the fork block), so the curve's output `xp[to] - y` is a value, not an LP amount.
The original `swap(fUSD -> nerve3LP)` paid that value out as LP tokens (and took it off the pool's
LP balance), so every swap overpaid by the virtual price: for 10,000 fUSD it paid 9,882.47 LP
instead of 9,853.05. `swapUnderlying` already applied the virtual price, so the attack's loop
(`swap`, `removeLiquidityOneToken`, `swapUnderlying`) turned that gap into fUSD. With the fix,
`swap` pays the LP's fair amount and each loop loses fees instead: over the 7 loops the
attacker's 51,192.78 fUSD shrinks to 50,649.74 fUSD, which Ellipsis turns into 49,428.04 BUSD,
less than the 50,040 BUSD owed to ForTube. The repayment reverts with
`BEP20: transfer amount exceeds balance`, the whole flash loan reverts, and the metapool keeps its
160,453.48 fUSD (on the original code the attack leaves it 70,948.07 fUSD and keeps 39,052.28 BUSD).

**Provenance.** [BlockSec's analysis](https://blocksec.com/blog/the-analysis-of-nerve-bridge-security-incident)
gives the cause as `swap` ignoring the LP token's virtual price while `swapUnderlying` applies it,
the bug used against Synapse (another Saddle fork) on 6 November 2021, nine days earlier. Saddle fixed its
`MetaSwapUtils` in the commit linked above; no Nerve fix was published. The patch adopts that
commit's `_calculateSwap` hunk verbatim, adjusted only to this fork's local `getY` and
`getAPrecise`. The commit's other hunks (admin-fee scaling in `_calculateWithdrawOneTokenDY` and
`swapUnderlying`, a fee estimate in `calculateSwapUnderlying`) correct fee accounting and quotes
off this exploit's path and are left out. The stale
`baseVirtualPrice` cache is not the cause. At the fork block the cached price (1.002986474004989400) and the base pool's live
`getVirtualPrice()` (1.002986474005025420) differ by about 4e-14, and the patched library still
uses the unchanged cache, yet the attack fails.

**Verified with Foundry.** The original is the verified MetaSwap source
[sources/MetaSwap_d0fBF0/contracts_meta_MetaSwapUtils.sol](sources/MetaSwap_d0fBF0/contracts_meta_MetaSwapUtils.sol),
the patched copy [patch/src/contracts/meta/MetaSwapUtils.sol](patch/src/contracts/meta/MetaSwapUtils.sol)
([patch/fix.diff](patch/fix.diff)). The math runs in the `MetaSwapUtils` library at
`0x91d1dB…4E65`, which the MetaSwap logic delegatecalls. [patch/build-runtime.py](patch/build-runtime.py)
checks that the verified source (solc 0.6.12, 10000 runs) reproduces that library's deployed
runtime, apart from the metadata hash and its own call-protection address, and compiles the patched
copy into `patch/runtime/0x91d1…4e65.hex`, which [test/NerveBridge_patch.sol](test/NerveBridge_patch.sol)
etches over the library at the PoC's fork block.

```bash
python3 patch/build-runtime.py
_shared/run_poc.sh 2021-12-NerveBridge_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_drainsMetapool` (control, original code) | PASS: attacker keeps 39,052.28 BUSD; metapool fUSD 160,453.48 → 70,948.07 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `BEP20: transfer amount exceeds balance` at the flash-loan repayment; attacker keeps 0 BUSD; metapool fUSD and LP balances unchanged (160,453.48 fUSD) |
| `test_patched_roundTripLosesValue` (one loop by a plain user) | PASS: 50,000 fUSD in, 49,923.15 fUSD out |
| `test_patched_swapPricesLpAtVirtualPrice` (functionality) | PASS: 10,000 fUSD buys 9,853.05 LP, equal to `calculateSwap()` and to the original's 9,882.47 divided by the virtual price; selling it back returns 9,984.03 fUSD |

The EVM Playground above has no Patched mode for this page: the bug is in the `MetaSwapUtils`
library behind the MetaSwap clone, and the Playground has no source view of the clone, its logic
or the library to patch.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has several
unrelated PoCs that fail under a whole-project `forge build`):

```bash
_shared/run_poc.sh 2021-12-NerveBridge_exp --mt testExp -vvvvv
```

- RPC: a **BSC archive** endpoint serving historical state at block **12,653,565** is required.
  `foundry.toml` aliases `bsc = https://bsc-mainnet.public.blastapi.io`; most pruned public BSC RPCs fail
  with `header not found` / `missing trie node` at this old block.
- Result: `[PASS] testExp()` with `final busd profit: 39052`.

Expected tail:

```
Ran 1 test for test/NerveBridge_exp.sol:ContractTest
[PASS] testExp() (gas: 2835700)
Logs:
  final busd profit:  39052

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*Reference: BlockSec — "The analysis of Nerve Bridge security incident" — https://blocksecteam.medium.com/the-analysis-of-nerve-bridge-security-incident-ead361a21025*
