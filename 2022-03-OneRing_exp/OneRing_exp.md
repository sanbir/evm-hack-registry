# OneRing Finance Exploit — LP Tokens Were Valued by Adding Both Reserves, and a Large Swap Makes That Sum Bigger

> **Vulnerability classes:** vuln/oracle/price-manipulation · vuln/oracle/spot-price · vuln/governance/flash-loan-attack

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).

---

## Key info

| | |
|---|---|
| **Loss** | 1,526,751.53 USDC in this reproduction (about $1.45M in the first public reports) |
| **Vulnerable contract** | `getUSDBalanceFromUnderlyingBalance()` in OneRing's strategies, for example SpookySwap MAI/USDC — `0xc5400B93C1e79Fc36a08b94d3DdC8071b7899785`. The vault `0x4e332D616b5bA1eDFd87c899E534D996c336a2FC` uses this value for its share price |
| **Flash source** | USDC/wAnyRING Uniswap-V2-style pair — `0xbcab7d083Cf6a01e0DdA9ed7F8a02b47d125e682` |
| **Chain / block / date** | Fantom / 34,041,499 / Mar 2022 |
| **Bug class** | Price manipulation: the value of an LP token is `reserve0 + reserve1`, and anyone can change this sum with a swap |

---

## TL;DR

OneRing's vault holds LP tokens of three stablecoin pools. To find out what they are worth, it added the two balances of a
pool: 5 million USDC + 5 million FRAX = $10 million. This looks right, because each coin costs a dollar. **But a large
swap makes the sum bigger**, although the pool isn't worth more. The attacker deposited 80 million borrowed USDC. The
vault itself used half of them for such swaps, then measured the result with the wrong formula and gave the attacker too
many shares. With these shares the attacker took the LP tokens of other users.

1. The attacker borrows 80,000,000 USDC with a flash swap ([output.txt:24](output.txt)).
2. They call `depositSafe()`. The vault swaps 40 million USDC in three small pools and adds the rest as liquidity. One pool
   now holds 26.8 million USDC and only 4.4 million MAI ([output.txt:193](output.txt)).
3. The vault values the new LP tokens at about **$44.6 million**. A fair value is about **$26.4 million**. The attacker gets
   41,965,511 shares ([output.txt:1292](output.txt)). The correct number is 24,883,526.
4. They call `withdraw()` at once and get **81,534,752 USDC** ([output.txt:2104](output.txt)).
5. They repay 80,008,000.81 USDC and keep **1,526,751.53 USDC** ([output.txt:7](output.txt)).

---

## Root cause

Each strategy calculates the value of its LP tokens like this:

```solidity
uint256 _amount0 = _reserves0.mul(_bal).div(_totalSupply);
uint256 _amount1 = _reserves1.mul(_bal).div(_totalSupply);
...
_amount =
    _amount0.mul(_vaultUnit).div(_token0Unit) +   // ⚠️ x + y
    _amount1.mul(_vaultUnit).div(_token1Unit);
```
(`getUSDBalanceFromUnderlyingBalance()`; the original lines are in [patch/fix.diff](patch/fix.diff), the function is in
[SpiritFantomFraxUsdcStrategy.sol:436](patch/src/SpiritFantomFraxUsdcStrategy.sol#L436))

These pools follow the rule `x × y = k`. A swap keeps the product, but not the sum. **The sum is smallest when the pool is
in balance, and every large swap makes it bigger.** This is what the attacker's deposit did to the MAI/USDC pool:

| MAI/USDC pool | USDC | MAI | `x + y` | `2 × √(x × y)` |
|---|---:|---:|---:|---:|
| Before | 10,800,747 | 10,834,404 | $21.6 million | $21.6 million |
| After the swap of 16 million USDC | 26,800,747 | 4,371,503 | **$31.2 million** | $21.6 million |

Nobody gave this pool 9.5 million dollars. The trader paid a terrible price, and the formula counts this loss as value of the
pool.

The vault then uses this number for the share price. For all three pools together:

| Pool | New LP tokens, counted by OneRing | Fair value |
|---|---:|---:|
| MAI/USDC (SpookySwap) | $18.61 million | $12.92 million |
| FRAX/USDC (SpiritSwap) | $16.92 million | $7.67 million |
| MIM/USDC (SpiritSwap) | $9.07 million | $5.85 million |
| **Sum** | **$44.60 million** | **$26.45 million** |

(Calculated from the reserves in [output.txt:193-229](output.txt), [output.txt:318-356](output.txt) and
[output.txt:430-466](output.txt).)

So the attacker received 90.9% of all shares. When they withdrew, the vault gave them 90.9% of **all** LP tokens: their own
and a large part of those that belonged to others. The withdrawal swaps the coins back, so the attacker also got back most
of what the bad swaps had cost.

### What is not the cause

- **Reentrancy.** An older version of this page blamed a missing `nonReentrant`. But `depositSafe()` and `withdraw()` run
  one after the other. No call enters the vault while another one is still open. A reentrancy lock wouldn't change
  anything.
- **Rounding.** The attacker got 69% too many shares. This isn't a rounding error.
- **`minOut = 1`.** This parameter protects the person who deposits. The attacker didn't need protection.
- **Deposit and withdrawal in one transaction.** This made the attack possible with borrowed money. A waiting time would
  make it harder, but the wrong price would remain.

---

## Preconditions

- The vault converts the deposit into LP tokens itself, with a swap in a pool that is small compared to the deposit.
- The share price uses the pool's reserves of this moment.
- 80 million USDC. A flash swap gives them for a fee of 8,000 USDC.

---

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant F as Flash source
    participant V as OneRing vault
    participant P as Three stablecoin pools

    A->>F: borrow 80,000,000 USDC
    A->>V: depositSafe(80M USDC)
    V->>P: swap 40M USDC for MAI, FRAX and MIM
    V->>P: add liquidity
    rect rgb(255,235,238)
    V->>P: value = reserve0 + reserve1
    Note over V: counts $44.6M instead of $26.4M
    end
    V-->>A: 41,965,511 shares
    A->>V: withdraw all shares
    V->>P: remove liquidity, swap back
    V-->>A: 81,534,752 USDC
    A->>F: repay 80,008,001 USDC
    Note over A: profit 1,526,752 USDC
```

```mermaid
flowchart TD
    B["Pool in balance<br/>10.8M USDC and 10.8M MAI"] --> S["Swap 16M USDC"]
    S --> N["26.8M USDC and 4.4M MAI"]
    N --> X["x + y<br/>21.6M becomes 31.2M"]
    N --> Y["2 x sqrt(x * y)<br/>21.6M stays 21.6M"]
    X --> BAD["Too many shares<br/>for the attacker"]
    Y --> OK["Correct number of shares"]

    style X fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style BAD fill:#ffcdd2,stroke:#c62828
    style Y fill:#c8e6c9,stroke:#2e7d32
    style OK fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Use the fair price for LP tokens**: `2 × √(x × y)` for two coins that cost one dollar each. In general,
   `2 × √(x × y × price0 × price1)` with prices from an independent oracle. A swap can't raise this number, apart from
   its fee.
2. **Never use a sum of reserves as a price.** This is a well-known mistake. The formula in point 1 has been public since
   2020.
3. **Check the result of large deposits.** If a deposit of 80 million raises the vault's value by only 44.6 million, something
   is wrong. The vault can limit the price change that its own swap causes.
4. **Add a waiting time or a small withdrawal fee** as a second layer. It stops attacks with flash loans.

---

## Fix

**Value the strategies' stablecoin LP at 2·sqrt(reserve0·reserve1) instead of reserve0 + reserve1.**
The vault does not price OShare itself: `getSharePrice()` and `withdraw()` use
`balanceWithInvested()`, which is `MultiStrategy.investedBalanceInUSD()`, the sum of each
sub-strategy's `getUSDBalanceFromUnderlyingBalance(lpBalance)`. That function took the strategy's
share of both reserves of its Uniswap-V2 stablecoin pair and added them up at $1 each. The fix
returns `2 * sqrt(amount0 * amount1)` instead (both amounts scaled to 18 decimals), via a small
internal `_sqrt` helper. Nothing else changes: no storage, no external interface. The same
`MasterChefBaseStrategy` code is compiled into all three funded sub-strategies (Spooky MAI/USDC,
Spirit FRAX/USDC, Spirit MIM/USDC), so the same hunk is applied to each:

```diff
             uint256 _token1Unit = uint256(10) **
                 uint256(ERC20(_token1).decimals());
 
-            _amount =
-                _amount0.mul(_vaultUnit).div(_token0Unit) +
-                _amount1.mul(_vaultUnit).div(_token1Unit);
+            // fair LP value at $1 per token: 2 * sqrt(x * y), not x + y (a swap cannot lower x * y)
+            _amount = _sqrt(
+                _amount0.mul(_vaultUnit).div(_token0Unit).mul(
+                    _amount1.mul(_vaultUnit).div(_token1Unit)
+                )
+            ).mul(2);
+        }
+    }
+
+    function _sqrt(uint256 y) internal pure returns (uint256 z) {
+        if (y > 3) {
+            z = y;
+            uint256 x = y / 2 + 1;
+            while (x < z) {
+                z = x;
+                x = (y / x + x) / 2;
+            }
+        } else if (y != 0) {
+            z = 1;
         }
     }
```

**Why it stops the exploit.** There is no reentrancy in this attack: `depositSafe()` and
`withdraw()` are two ordinary calls in a row. The profit comes from the LP price. Each strategy
swaps half of its slice of the 80M USDC into its own pair and adds liquidity, leaving the pools
heavily skewed toward USDC; in a constant-product pair that swap raises `x + y` while `x * y` only
grows by the fee. On the original code the new LP is therefore overvalued: the deposit mints
41,965,511 OShare (24,883,526 with the fix), so the attacker's shares claim more than the LP it
added, and the same-transaction `withdraw()` pays out 81,534,752.34 USDC, taking other OShare
holders' LP with it (the vault's invested balance falls from 4,448,686 to 2,809,139 USD). With
fair pricing the deposit is credited at what the LP is worth at $1 per token and the
withdraw returns 79,926,181.58 USDC, less than the 80,008,000.81 owed to the flash-swap pair, so
the repayment fails with `WERC10: transfer amount exceeds balance` and the whole transaction
reverts. Even with the attacker's own 80M USDC (no loan to repay), the round trip loses about
73,818 USDC instead of gaining 1.5M. At rest the pools are balanced and the two formulas agree:
the patched share price is 1.062757 against 1.062759 originally.

**Provenance.** [Fairyproof's analysis](https://fairyproof.substack.com/p/fairyproofs-analysis-of-the-attack-on-onering-finance-94d25b66f63c)
identifies `getUSDBalanceFromUnderlyingBalance`'s sum-of-reserves LP price as the bug and
recommends Alpha Homora's fair LP token pricing;
[SlowMist's post-mortem](https://slowmist.medium.com/post-mortem-analysis-of-onering-incident-d6166354e46e)
likewise says OShare was priced from the pair's reserves. OneRing paused its vaults and we found no
published fix commit or fixed redeploy, so the code is ours: the fair-pricing formula
`2 * sqrt(r0 * r1 * p0 * p1)` with `p0 = p1 = $1`, the same $1-per-stablecoin assumption the
original sum already made. The two other sub-strategies (Spooky TUSD/USDC, Spirit DAI/USDC)
contain the same function but hold no LP at the fork block and receive no USDC in the attack, so
they are left unpatched here; a production fix would update them too. The loss does not come from a missing
`nonReentrant` guard or from rounding (a reentrancy guard would not stop two sequential calls),
but from the manipulable LP valuation.

**Verified with Foundry.** The Playground has no Patched mode for this page: the vault and its
strategies have no source in the Playground bundle (FTMScan is offline and Etherscan V2 does not
serve Fantom), so this patch is checked in Foundry only. The three sub-strategy implementations
are verified on FTMScan; [patch/src/](patch/src/SpiritFantomMimUsdcStrategy.sol) holds those
verified sources as mirrored by
[smart-contract-sanctuary-fantom](https://github.com/tintinweb/smart-contract-sanctuary-fantom),
with the fix applied. [patch/build-runtime.py](patch/build-runtime.py) reverse-applies
[patch/fix.diff](patch/fix.diff), shows that each original source recompiles (solc 0.6.12,
optimizer 200 runs) to exactly the implementation runtime in the fork state (metadata hash
excluded), and writes the patched runtimes to
[patch/runtime/](patch/runtime/0x511843eaff1550207950c728f3e8c989f5f50a2a.hex).
[test/OneRing_patch.sol](test/OneRing_patch.sol) etches them over the three implementations and
runs the PoC's attack against both versions:

```bash
python3 patch/build-runtime.py
_shared/run_poc.sh 2022-03-OneRing_exp --match-path test/OneRing_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_flashDepositWithdrawDrainsVault` (control, original code) | PASS: attacker keeps 1,526,751.528201 USDC; vault invested balance 4,448,686 → 2,809,139 USD |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `WERC10: transfer amount exceeds balance`; attacker gets 0, OShare supply, invested balance and share price unchanged |
| `test_patched_selfFundedRoundTripNoProfit` (80M USDC of the attacker's own) | PASS: 80,000,000 USDC in, 79,926,181.58 out; vault invested balance not reduced |
| `test_patched_sharePriceUnchangedAtRest` (honest pricing) | PASS: invested balance 4,448,680 vs 4,448,686 USD, share price 1.062757 vs 1.062759 (within 0.1%) |
| `test_patched_depositAndWithdrawStillWork` (honest user) | PASS: `deposit()` 10,000 USDC mints 9,400.16 OShare; `withdraw()` returns 9,962.70 USDC |

---

## How to reproduce

```bash
_shared/run_poc.sh 2022-03-OneRing_exp --mt testExploit -vvvvv
```

- RPC: Fantom archive (block 34,041,499). `foundry.toml` uses `fantom-mainnet.public.blastapi.io`.
- Result: `[PASS] testExploit()` — `After exploit, USDC balance of attacker: 1526751528201` (~$1.526M).

---

*Reference: OneRing Finance flash-deposit reentrancy, Fantom, Mar 2022 (~$1.45M).*
