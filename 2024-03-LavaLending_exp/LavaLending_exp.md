# Lava Lending Exploit — A 26,001 USDC Fee Payment Makes the LP Token Look 74% More Valuable

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/oracle/missing-validation · vuln/defi/donation-attack

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at [this project folder](.).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [WrapperOracle.sol](sources/WrapperOracle_774687/src_UniV3_oracle_WrapperOracle.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **~$340K** — ~234K stablecoins (USDC + USDCe + USDT) + 20.33 WETH + 8.53 wstETH drained from the LavaLending Aave-style pool |
| **Vulnerable contract** | `UniV3Wrapper`, the USDC/USDCe LP token — [`0xF6b3C18023C1e387A673B3101C73FC985290FBD9`](https://arbiscan.io/address/0xF6b3C18023C1e387A673B3101C73FC985290FBD9#code), behind the proxy `0x10bdA01aC4E644fD84a04Dab01E15A5eDcEE46dD`. `WrapperOracle` ([`0x7746872c6892bCfB4254390283719f2Bd2D4Da76`](https://arbiscan.io/address/0x7746872c6892bCfB4254390283719f2Bd2D4Da76#code)) uses its numbers |
| **Victim pool** | LavaLending lending pool (`InitializableImmutableAdminUpgradeabilityProxy`) — `0x403049E886b13E42C149f15450CEB795216cddC6` |
| **Attacker EOA** | [`0x851aA754c39bF23CdaAC2025367514dfd7530418`](https://arbiscan.io/address/0x851aA754c39bF23CdaAC2025367514dfd7530418) |
| **Attacker contracts** | [`0x3e52C217a902002CA296fe6769C22fEdAEE9FDA1`](https://arbiscan.io/address/0x3e52c217a902002ca296fe6769c22fedaee9fda1), [`0x42faE47296b26385C4a5b62C46E4305A27C88988`](https://arbiscan.io/address/0x42fae47296b26385c4a5b62c46e4305a27c88988) |
| **Attack tx** | [`0xcb1a2f5eeb1a767ea5ccbc3665351fadc1af135d12a38c504f8f6eb997e9e603`](https://arbiscan.io/tx/0xcb1a2f5eeb1a767ea5ccbc3665351fadc1af135d12a38c504f8f6eb997e9e603) |
| **Chain / block / date** | Arbitrum / 195,240,642 / **March 27, 2024** |
| **Compiler** | `WrapperOracle`: Solidity `v0.8.20`, optimizer **1 run**; lending pool proxy: `v0.6.12` |
| **Bug class** | Wrong condition: a limit on unclaimed fees works only when both tokens are over it, so fees in one token have no limit |

---

## TL;DR

Lava accepted a USDC/USDCe LP token as collateral. The token's price included trading fees that nobody had claimed yet. There was a limit on these fees, but it worked only if both tokens were over it. The attacker withdrew almost all liquidity from the LP token, paid 26,001 USDC as a fee in one token only, and made the LP price jump by 74%. With the overpriced collateral they borrowed everything Lava had.

1. The attacker takes flash loans and puts about **6.4M USDC and USDCe** into the LP token. The LP tokens become
   collateral in Lava ([output.txt:2380](output.txt), [output.txt:2585](output.txt)).
2. From a second account they borrow the same LP tokens back and withdraw the liquidity. The LP token is now almost
   empty: only about **111 USDC** is left in it ([output.txt:2755](output.txt), [output.txt:2886](output.txt)).
3. They take a 1 USDC flash loan from the Uniswap pool and return **26,001 USDC**. Uniswap shares the extra 26,000 USDC
   between the liquidity providers as fees ([output.txt:2925](output.txt), [output.txt:2943](output.txt)). About 82 USDC
   goes to the LP token.
4. The LP token now reports 192.72 USDC instead of about 111. The price of every LP token rises by **74%**
   ([output.txt:2722](output.txt), [output.txt:3031](output.txt)). The LP collateral from step 1 "grows" from $6.4M to
   $11.1M.
5. They borrow all USDCe, USDC, USDT, WETH and wstETH from Lava ([output.txt:2969](output.txt)) and repay the flash loans.

---

## Background — what LavaLending / WrapperOracle do

Lava Lending was a copy of Aave on Arbitrum. One of the accepted collaterals was a wrapper token: it holds a liquidity
position in the Uniswap V3 USDC/USDCe pool and divides it into shares.

The value of one share is simple:

```
share price = (USDC and USDCe in the position + unclaimed fees) ÷ number of shares
```

The wrapper calculates the top part in `getAssetsBasedOnPrice()`. `WrapperOracle` multiplies the amounts by Chainlink
prices and divides by the number of shares.

Unclaimed fees are easy to increase: anyone can pay extra fees to a Uniswap pool. The authors knew this. The wrapper has
a function `_limitFees()` that allows only as much as a yearly return of 300% would give.

---

## The vulnerable code

```solidity
uint256 max0 = (invested0 * maxAprPercent / 100) * passedTime / 365 days;   // limit for USDC fees
uint256 max1 = (invested1 * maxAprPercent / 100) * passedTime / 365 days;   // limit for USDCe fees
if (totalFees0 > max0 && totalFees1 > max1) {                               // ⚠️ both must be over
    return (max0, max1);
} else {
    return (totalFees0, totalFees1);                                         // ⚠️ otherwise: no limit
}
```
([UniV3Wrapper on Arbiscan](https://arbiscan.io/address/0xF6b3C18023C1e387A673B3101C73FC985290FBD9#code), file
`LiquidityProviderBase.sol`, lines 251-267. The same function after our fix: [LiquidityProviderBase.sol:251](patch/src/src/UniV3/LiquidityProviderBase.sol#L251-L264).)

Normal trading creates fees in both tokens, so `&&` looks harmless. But a flash loan fee can be paid in one token. Then
`totalFees1 > max1` is false and the USDC fees are counted in full.

---

## Root cause — why it was possible

**The fee limit is skipped when only one token is over it.** The attacker paid the fee in USDC only.

Two more facts made a small payment powerful:

- **The wrapper was almost empty.** 82 USDC is nothing next to 6.4M, but a lot next to 111 USDC. Anyone who owns almost
  all shares can empty the wrapper by withdrawing them.
- **The collateral still counted.** The attacker's first account had deposited LP shares in Lava. The second account
  borrowed the same shares and withdrew the liquidity. Lava still counted 63.4 quadrillion shares as collateral and
  multiplied them by the new price.

### What is not the cause

- **The fixed 1:1 price.** The oracle values USDC and USDCe at their Chainlink prices, not at the pool's current price.
  This is a good protection. At this price the LP token was worth what it really held: the price was the same before and
  after the big swap ([output.txt:2185](output.txt), [output.txt:2722](output.txt)).
- **The 5.49M USDCe swap.** It moved the pool's price into the range of the wrapper's position, so that the wrapper
  would receive a part of the fee. It didn't change the LP price.

---

## Preconditions

- The LP token is accepted as collateral and can also be borrowed.
- One user can own almost all shares of the wrapper and withdraw them.
- Capital for one transaction. Balancer, Aave and Uniswap provided it.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Amount | Trace |
|---|---|---:|---|
| 1 | Flash loan from Balancer | 2,332.9 WETH, 2.09M USDC, 2.79M USDCe | [output.txt:1735-1759](output.txt) |
| 2 | A helper borrows most existing LP shares from Lava. Later they are withdrawn | 988,680,292,585,834 shares | [output.txt:2136](output.txt) |
| 3 | Swap USDCe to USDC, so that the wrapper's position becomes active | 5.49M USDCe | [output.txt:2296](output.txt) |
| 4 | Deposit into the wrapper | 3.2M USDC + 3.2M USDCe | [output.txt:2380](output.txt) |
| 5 | Deposit WETH in Lava | 2,297.18 WETH | [output.txt:2516](output.txt) |
| 6 | Deposit LP shares in Lava. This collateral goes to a second account, `Borrower` | worth $6.4M | [output.txt:2585](output.txt) |
| 7 | Borrow the LP shares back against the WETH | same shares | [output.txt:2755](output.txt) |
| 8 | Withdraw them from the wrapper | 3.26M USDC + 3.27M USDCe | [output.txt:2886-2890](output.txt) |
| 9 | Pay a 26,000 USDC fee to the Uniswap pool | 26,001 USDC for a 1 USDC loan | [output.txt:2943](output.txt) |
| 10 | `Borrower` borrows everything | see below | [output.txt:2969](output.txt) |
| 11 | Swap back and repay all flash loans | | [output.txt:4043](output.txt) |

### The LP price before and after the fee

| | Before | After |
|---|---:|---:|
| Shares of the wrapper | 64,662,416,988,955,186 | 1,097,126,341,305 |
| Assets that the wrapper reports | 6,530,148.61 USDC | 192.72 USDC |
| Price from the oracle | 1.00996 × 10²⁶ | **1.75676 × 10²⁶** |
| Trace | [output.txt:2720-2722](output.txt) | [output.txt:3025-3031](output.txt) |

Without the fee, the last shares would be worth 110.8 USDC. The other 81.9 USDC is the wrapper's part of the 26,000 USDC.

### Why the attacker needed the higher price

`Borrower` took 2,353 WETH, about 161,600 in stablecoins and 8.5 wstETH, together about $8.6M. Its collateral was really
worth $6.4M. At the wrong price it counted as $11.1M, so Lava allowed all five loans.

Most of this WETH was the attacker's own deposit from step 5. They left that deposit behind, together with the first
account's debt.

### Profit / loss accounting (attacker, end of tx)

| Asset | Amount | Trace |
|---|---:|---|
| USDCe | 96,215.53 | [output.txt:4302](output.txt) |
| USDC | 77,477.43 | [output.txt:4334](output.txt) |
| USDT | 60,349.02 | [output.txt:4316](output.txt) |
| WETH | 20.3329 | [output.txt:4325](output.txt) |
| wstETH | 8.5255 | [output.txt:4311](output.txt) |

This is about $340K at the prices of that day.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant W as LP wrapper
    participant L as Lava
    participant U as Uniswap pool
    participant B as Borrower (attacker)

    A->>W: deposit 6.4M USDC and USDCe
    A->>L: LP shares as collateral for Borrower
    A->>L: borrow the same LP shares
    A->>W: withdraw 6.5M
    Note over W: about 111 USDC left
    A->>U: borrow 1 USDC, return 26,001 USDC
    U-->>W: about 82 USDC in fees
    rect rgb(255,235,238)
    B->>L: borrow everything
    L->>W: what is a share worth?
    W-->>L: 74% more than before
    L-->>B: 2,353 WETH, stablecoins, wstETH
    end
```

### The limit that did nothing

```mermaid
flowchart TD
    F["Unclaimed fees<br/>USDC: 82, USDCe: about 0"] --> Q{"USDC over the limit<br/>AND<br/>USDCe over the limit?"}
    Q -->|"no: USDCe is not"| N["Count all 82 USDC<br/>share price +74%"]
    Q -->|"yes"| Y["Count only the limit"]
    F --> P{"Fixed code:<br/>check each token alone"}
    P --> G["USDC fees cut to about 0<br/>share price unchanged"]

    style N fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style G fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Limit each token on its own.** `min(fees0, max0)` and `min(fees1, max1)`.
2. **Don't count fees that arrived in the same block.** Send them to the protocol, or add them slowly.
3. **Never let the wrapper become almost empty.** Lock some shares forever, as many vaults do. Then a small payment can't
   move the price of a share.
4. **Don't let users borrow an LP token that is also collateral.** Here the attacker could destroy the liquidity behind
   their own collateral.
5. **Set a maximum change for the share price.** A stablecoin LP token should not gain 74% in one transaction.

---

## Fix

**Cap the LP wrapper's unclaimed fees per token and sweep same-block fees to the protocol.** The
fix is in the LP wrapper, not in `WrapperOracle`: `_limitFees()` in the wrapper implementation
(`UniV3Wrapper` at `0xf6b3c1…`, behind the `USDC_USDC_LP` proxy) now caps token0 and token1 fees
each against their own APR limit, instead of only when both tokens overflow. A second
`_compound()` in the same block now collects the pending fees as protocol fees instead of
returning early. Nothing else changes: same storage layout, same external interface, and
`WrapperOracle` is untouched.

```diff
         /// @dev Calculating APR as a ratio of fees / liquidity is a rough estimate for the APR as it depends on
-        /// the ratio of assets. We only limit fees when both token0 and token1 fees overflow.
+        /// the ratio of assets. Each token's fees are limited on their own, so fees earned in only one token are capped too.
         uint256 max0 = (invested0 * maxAprPercent / 100) * passedTime / 365 days;
         uint256 max1 = (invested1 * maxAprPercent / 100) * passedTime / 365 days;
-        if (totalFees0 > max0 && totalFees1 > max1) {
-            return (max0, max1);
-        } else {
-            return (totalFees0, totalFees1);
-        }
+        amount0 = totalFees0 > max0 ? max0 : totalFees0;
+        amount1 = totalFees1 > max1 ? max1 : totalFees1;
     }
```

```diff
     function _compound() internal notPaused returns (uint256 amount0, uint256 amount1, uint128 liquidityAdded) {
-        if (totalLiquidity == 0 || lastCompoundTime == block.timestamp) return (0, 0, 0);
+        if (totalLiquidity == 0) return (0, 0, 0);
+        if (lastCompoundTime == block.timestamp) {
+            // Second compound in this block: fees earned since the first one are protocol fees.
+            // They are collected but not added to balance0/balance1 (skim() sends them to the owner).
+            pool.burn(tickLower, tickUpper, 0);
+            pool.collect(address(this), tickLower, tickUpper, type(uint128).max, type(uint128).max);
+            return (0, 0, 0);
+        }
         _collectFees();
```

**Why it stops the exploit.** `WrapperOracle` values the LP through
`getAssetsBasedOnPrice()`, which adds the wrapper's unclaimed Uniswap V3 fees (after
`_limitFees()`) to its liquidity. Near the end of the attack, after borrowing its LP back and
withdrawing it, the attacker takes a 1 USDC flash on the USDC/USDCe pool and repays it with
26,001 USDC. The excess is paid to the in-range LPs as fees, in USDC only. The wrapper's share is
about 82 USDC, while the wrapper now holds only about 111 USDC of liquidity. Because no USDCe fees
were paid, the old cap never applied: the wrapper reported 192.72 USDC of assets and the LP price
rose from 1.0099e26 to 1.7568e26 (+74%), which is what let the aLP collateral cover every
borrow. With the per-token cap, one second after the block's compound the USDC fee limit is
essentially zero: the wrapper reports 110.79 USDC and the LP stays at 1.0099e26. The USDCe, USDC
and USDT borrows still fit, but the 2,353 WETH borrow fails with `11` (collateral cannot cover
the new borrow) and the whole transaction reverts, so the lending pool keeps all its reserves.
The second change closes the same-block window for withdrawers: fees paid after the block's first
compound no longer go to whoever withdraws next.

**Provenance.** These are the two changes in Lava's post-mortem
([hackmd.io/@LavaSecurity/03282024](https://hackmd.io/@LavaSecurity/03282024), as quoted by the
[Quadriga case study](https://quadrigainitiative.com/casestudy/lavalendingflashloanattack.php)):
limit fees "even if they are generated only with one token", and claim pending fees as protocol
fees when `compound` runs a second time in one block. No fix commit or patched redeploy is public
(the `USDC_USDC_LP` proxy still points at the same implementation), so the code is ours. Same-block
fees are collected to the wrapper without crediting `balance0`/`balance1`, the same place the
existing cap already leaves excess fees for `skim()` to send to the owner. Both changes are in
the wrapper's fee accounting. The big swap only moves the pool's tick from -1 to 1, into the
wrapper's `[0, 2]` range, so that the fee accrues to it.

**Verified with Foundry.** The patched source
([patch/src/src/UniV3/LiquidityProviderBase.sol](patch/src/src/UniV3/LiquidityProviderBase.sol))
is compiled with the on-chain contract's exact compiler settings, immutables carried over, and
etched over the `UniV3Wrapper` implementation at the fork block
([patch/runtime/](patch/runtime/0xf6b3c18023c1e387a673b3101c73fc985290fbd9.hex)).
[test/LavaLending_patch.sol](test/LavaLending_patch.sol) runs the same attack against both
versions:

```bash
_shared/run_poc.sh 2024-03-LavaLending_exp --match-path test/LavaLending_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_drainsLendingPool` (control, original code) | PASS: all five reserves emptied; attacker keeps 20.33 WETH, 77,477 USDC, 96,215 USDCe, 60,349 USDT, 8.53 wstETH |
| `test_vulnerable_usdcFeeDonationInflatesLpPrice` (control, original code) | PASS: a 26,001 USDC fee after the block's compound lifts the LP price from 1.0100e26 to 1.0295e26 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `11`; USDCe 48,527, USDC 52,755, USDT 60,349, WETH 20.33 and wstETH 8.53 stay in the pool |
| `test_patched_usdcFeeDonationDoesNotMoveLpPrice` | PASS: the same donation moves the LP price by less than 0.00001% |
| `test_patched_depositAndWithdrawStillWork` | PASS: a 10,000 USDC + USDCe deposit withdraws 9,999.999999 in the next block |
| `test_patched_sameBlockFeesGoToProtocol` | PASS: a withdrawal in the same block as a 26,001 USDC fee returns the deposit only; 16,332.82 USDC of fees stay in the wrapper for `skim()` |

The original `testExploit` in this folder fails at the fork block with `CreateCollision` (the
address its `new Helper()` deploys to already holds code in the fork state), with or without the
patch test; the patch test deploys its contracts with `CREATE2`.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed wrapper. "Go to the fix" stops at the capped USDC fees during the
first drain borrow; the walkthrough follows the attack until the WETH borrow reverts.

---

## How to reproduce

```bash
_shared/run_poc.sh 2024-03-LavaLending_exp --mt testExploit -vvvvv
```

- RPC: an **Arbitrum archive** endpoint is required (fork block `195_240_642` is ~2 years old).
  `foundry.toml` pins `arbitrum = "https://arbitrum.drpc.org"`;
  most public Arbitrum RPCs prune this block and fail with `missing trie node`.
- Result: `[PASS] testExploit()` (gas ~5.46M). Full trace in [output.txt](output.txt).

Expected tail:

```
[PASS] testExploit() (gas: 5461201)
  Exploiter USDCe balance before attack: 0.000000
  Exploiter wstEth balance before attack: 0.000000000000000000
  Exploiter USDT balance before attack: 0.000000
  Exploiter WETH balance before attack: 0.000000000000000000
  Exploiter USDC balance before attack: 0.000000
  Exploiter USDCe balance after attack: 96215.533581
  Exploiter wstEth balance after attack: 8.525476552027716376
  Exploiter USDT balance after attack: 60349.016947
  Exploiter WETH balance after attack: 20.332935232888003060
  Exploiter USDC balance after attack: 77477.425666
```

---

## References

- Phalcon analysis: <https://twitter.com/Phalcon_xyz/status/1773546399713345965>
- LavaLending post-mortem: <https://hackmd.io/@LavaSecurity/03282024>
- Vulnerable source: [UniV3Wrapper on Arbiscan](https://arbiscan.io/address/0xF6b3C18023C1e387A673B3101C73FC985290FBD9#code)
- Price oracle: [WrapperOracle.sol](sources/WrapperOracle_774687/src_UniV3_oracle_WrapperOracle.sol)
- PoC: [test/LavaLending_exp.sol](test/LavaLending_exp.sol)
- Trace: [output.txt](output.txt)
