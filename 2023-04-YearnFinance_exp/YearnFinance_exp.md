# Yearn yUSDT Exploit — A Copy-Paste Mistake Pointed the USDT Vault at a USDC Market, and 10,000 USDT Became a Quadrillion Shares

> **Vulnerability classes:** vuln/logic/missing-validation · vuln/oracle/price-manipulation · vuln/defi/share-accounting

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the main DeFiHackLabs repo contains several unrelated PoCs that do not compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [yUSDT](sources/yUSDT_83f798/) (the iEarn/yearn vault) and [IEarnAPRWithPool](sources/IEarnAPRWithPool_dD6d64/) (the venue-selection `recommend()` oracle).

---

## Key info

| | |
|---|---|
| **Loss** | About **$11.5M** in the two real transactions. This reproduction ends with **1,964,642.66 USDC**, **1,780,391.61 DAI** and **1,369,200.11 yTUSD** (about $5.1M) |
| **Vulnerable contract** | `yUSDT`, an old iEarn vault — [`0x83f798e925BcD4017Eb265844FDDAbb448f1707D`](https://etherscan.io/address/0x83f798e925BcD4017Eb265844FDDAbb448f1707D#code). Its variable `fulcrum` holds the wrong address |
| **Victims** | Mainly the liquidity providers of Curve's **Y pool** (yDAI/yUSDC/yUSDT/yTUSD) — `0x45F783CCE6B7FF23B2ab2D70e416cdb7D6055f51`. They were left with worthless yUSDT |
| **Attacker EOA / contract** | PoC's `ContractTest` stands in for the attacker. |
| **Attack txs** | [`0x055cec4f…31e0328`](https://etherscan.io/tx/0x055cec4fa4614836e54ea2e5cd3d14247ff3d61b85aa2a41f8cc876d131e0328) · [`0xd55e43c1…759ecda95d`](https://etherscan.io/tx/0xd55e43c1602b28d4fd4667ee445d570c8f298f5401cf04e62ec329759ecda95d) |
| **Chain / block / date** | Ethereum mainnet / fork block **17,036,774** / **April 13, 2023** |
| **Compiler** | iEarn yToken: v0.5.x (the legacy yearn v1/iEarn style); IEarnAPRWithPool v0.5.x. |
| **Bug class** | Wrong address in the configuration: a vault for USDT counts and sells a USDC position |

References: [cmichel](https://twitter.com/cmichelio/status/1646422861219807233) · [Beosin](https://twitter.com/BeosinAlert/status/1646481687445114881).

---

## TL;DR

yUSDT is a vault for the stablecoin USDT. It can lend its USDT on several markets. One of them should have been bZx's market for
**USDT** (iUSDT). But the developers wrote the address of the market for **USDC** (iUSDC) into the code. For more than three
years nobody noticed, because the vault didn't use this market. The attacker used the mistake to bring the vault into a
strange state: it had shares, but it believed that it owned almost nothing. In this state new shares cost nearly nothing.

1. The attacker deposits 900,000 USDT and gets a large part of the shares ([output.txt:21133](output.txt)).
2. They buy 155,919.60 iUSDC and send them to the vault as a gift. The vault counts them as if they were USDT.
3. They withdraw. The vault pays out **all its real USDT**, 1,036,771.58 ([output.txt:21358](output.txt)). Only the iUSDC remain.
4. They call `rebalance()`. The vault sells the iUSDC and gets 161,384.38 **USDC** ([output.txt:21494](output.txt)). It doesn't
   know this token. Now it believes that it owns nothing.
5. They send 0.000001 USDT to the vault. This is now its whole known value, and 127,904 shares still exist. Then they deposit
   10,000 USDT and get **1,279,040,995,940,000 yUSDT** ([output.txt:21558](output.txt)).
6. Curve's pool still treats one yUSDT like a good dollar coin. The attacker sells a tiny part of the new yUSDT there and
   takes the pool's DAI, USDC and TUSD.

---

## Background — the iEarn/yToken model

iEarn was the first version of Yearn. Each vault takes one stablecoin and lends it where the interest is highest:
Compound, Aave, dYdX or bZx (which was called Fulcrum). Users get shares, for example yUSDT.

The value of one share is

```
price = (idle USDT + USDT in Aave + USDT in Fulcrum + ...) / number of shares
```

If somebody deposits, the vault calculates `new shares = deposit × all shares / known value`. **If the known value is almost zero
but shares still exist, this number becomes enormous.** This is normally impossible.

Curve's Y pool trades four of these share tokens. It asks each vault for its price and otherwise trusts that the shares are
good.

---

## The vulnerable code

### 1. The wrong address

```solidity
fulcrum = address(0xF013406A0B1d544238083DF0B93ad0d2cBE0f65f);   // ⚠️ iUSDC, but this is the vault for USDT
```
([yUSDT.sol:398](sources/yUSDT_83f798/yUSDT.sol#L398))

The vault for USDC has **the same address** in the same line ([yUSDC](sources/yUSDC_d6aD7a/)). There it is correct. The line was
copied.

### 2. The vault counts this market as USDT

```solidity
function balanceFulcrumInToken() public view returns (uint256) {
    uint256 b = balanceFulcrum();
    if (b > 0) {
        b = Fulcrum(fulcrum).assetBalanceOf(address(this));   // ⚠️ an amount of USDC, used as USDT
    }
    return b;
}
```
([yUSDT.sol:574-580](sources/yUSDT_83f798/yUSDT.sol#L574-L580))

### 3. `rebalance()` turns it into a token that the vault doesn't know

```solidity
function rebalance() public {                 // anyone can call it
    Lender newProvider = recommend();
    if (newProvider != provider) {
        _withdrawAll();                       // ⚠️ sells the iUSDC, and USDC arrives
    }
```
([yUSDT.sol:678-683](sources/yUSDT_83f798/yUSDT.sol#L678-L683))

---

## Root cause — why it's exploitable

**Nobody checked that the market lends the same token as the vault.** With the correct address, the attack ends at step 4: the vault
would sell iUSDT, get USDT back, and its value would stay the same.

With the wrong address, value can disappear from the vault's books:

| Moment | Real USDT | iUSDC, counted as USDT | USDC, **not counted** | Known value | Shares |
|---|---:|---:|---:|---:|---:|
| After the deposit | 1,036,771.58 | 0 | 0 | 1,036,771.58 | 949,590 |
| After the gift | 1,036,771.58 | 161,384.38 | 0 | 1,198,155.96 | 949,590 |
| After the withdrawal | 0 | 161,384.38 | 0 | 161,384.38 | 127,904 |
| After `rebalance()` | 0 | 0 | 161,384.38 | **0** | 127,904 |
| After 1 unit of USDT | 0.000001 | 0 | 161,384.38 | **0.000001** | 127,904 |

The next deposit of 10,000 USDT creates `10,000 × 127,904.10 / 0.000001` = **1.279 quadrillion shares**.

### What is not the cause

- **The interest rates.** An older version of this page blamed the oracle for interest rates. The attacker did change these
  rates: they repaid the Aave debts of many strangers so that the vault would leave Aave. This only makes sure that
  `rebalance()` calls `_withdrawAll()`. A vault with the correct address survives this.
- **The gift as such.** Without the wrong address, a gift makes all shares worth more, and the attacker loses money.
- **The higher share price.** The price rose from 1.0918 to 1.2618 ([output.txt:7-8](output.txt)). But the profit doesn't come
  from it. A high price makes the withdrawal cheaper in shares, so that enough shares remain for step 5.
- **Curve.** The pool believed the vault. It had no way to see the mistake.

---

## Preconditions

- `fulcrum` holds the address of a market for another token. This was true from the first day.
- `rebalance()` is public, and the attacker can influence which market it chooses.
- The attacker owns most of the shares for a moment, so that they can take out all real USDT.
- Other pools accept yUSDT. Without them, the new shares would have no value.
- 5M DAI, 5M USDC and 2M USDT. A Balancer flash loan gives them without a fee.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Result | Trace |
|---|---|---|---|
| 1 | Flash loan from Balancer; change some coins into USDT in the Y pool | working money | — |
| 2 | Repay the Aave USDT debts of a long list of strangers | Aave's interest rate for USDT falls to 0 | [output.txt:6-7](output.txt) |
| 3 | `yUSDT.deposit(900,000 USDT)` | +824,319.82 yUSDT; one share is worth 1.0918 USDT | [output.txt:21086](output.txt) |
| 4 | Buy 155,919.60 iUSDC for 161,384.38 USDC and **send them to the vault** | one share is "worth" 1.2618 USDT | [output.txt:21160-21204](output.txt) |
| 5 | `yUSDT.withdraw(821,686.31)` | **+1,036,771.58 USDT, all that the vault has** | [output.txt:21247-21358](output.txt) |
| 6 | **`yUSDT.rebalance()`** | the vault gets 161,384.38 USDC and doesn't count them | [output.txt:21491-21494](output.txt) |
| 7 | Send 1 unit of USDT (0.000001) to the vault | the known value is 0.000001 USDT | [output.txt:21514](output.txt) |
| 8 | **`yUSDT.deposit(10,000 USDT)`** | **+1,279,040,995,940,000 yUSDT** | [output.txt:21558](output.txt) |
| 9 | Sell 70,000 yUSDT in the Y pool | +5,989,516.74 yDAI | [output.txt:21660](output.txt) |
| 10 | Sell 400,000,000 yUSDT | +4,099,413.95 yUSDC | [output.txt:21760](output.txt) |
| 11 | Sell 99% of the rest | +1,369,200.11 yTUSD | [output.txt:21862](output.txt) |
| 12 | Change yDAI and yUSDC into DAI and USDC | 6,780,391.61 DAI and 5,126,027.04 USDC | [output.txt:22132](output.txt), [output.txt:22435](output.txt) |
| 13 | Repay the flash loan | — | [output.txt:22466-22480](output.txt) |

The rest is the profit: 1,964,642.66 USDC, 1,780,391.61 DAI and 1,369,200.11 yTUSD ([output.txt:9-11](output.txt)).

### Profit/loss accounting (post-flash-loan-repay, from [output.txt:9-11](output.txt#L9))

| Asset | Attacker ending balance |
|---|---:|
| USDC | **1,964,642.66** |
| DAI | **1,780,391.61** |
| yTUSD | **1,369,200.11** |

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant V as yUSDT vault
    participant B as bZx iUSDC
    participant C as Curve Y pool

    A->>V: deposit 900,000 USDT
    A->>B: buy 155,920 iUSDC
    A->>V: send the iUSDC as a gift
    Note over V: counts them as 161,384 USDT
    A->>V: withdraw
    V-->>A: 1,036,772 USDT, all real USDT
    A->>V: rebalance()
    rect rgb(255,235,238)
    V->>B: sell the iUSDC
    B-->>V: 161,384 USDC
    Note over V: USDC isn't counted, known value = 0
    end
    A->>V: send 0.000001 USDT, then deposit 10,000 USDT
    V-->>A: 1,279,040,995,940,000 yUSDT
    A->>C: sell yUSDT
    C-->>A: yDAI, yUSDC, yTUSD
```

### The wrong and the correct address

```mermaid
flowchart TD
    R["rebalance() sells the bZx position"]
    R --> W["fulcrum = iUSDC (real)"]
    R --> K["fulcrum = iUSDT (correct)"]
    W --> W1["USDC arrives"]
    W1 --> W2["The vault doesn't count it<br/>known value = 0"]
    W2 --> W3["Shares are almost free"]
    K --> K1["USDT arrives"]
    K1 --> K2["Known value stays the same"]

    style W fill:#fff3e0,stroke:#ef6c00
    style W2 fill:#ffcdd2,stroke:#c62828
    style W3 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style K2 fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each magic number

- **900,000 USDT**: enough to own most of the shares for a moment.
- **114%** in the size of the gift: the gift must be a little larger than the vault's USDT in Aave. Then the attacker can take
  out all real USDT and still leave some shares. 127,904 shares remain. Without them, step 8 wouldn't work.
- **`+ 1` in the withdrawal**: avoids that rounding leaves some USDT in the vault.
- **1 unit of USDT**: the vault divides by its known value. With 0 the call would fail.
- **10,000 USDT**: any amount works. The result is far more yUSDT than Curve's pool can take.

---

## Remediation

1. **Check that every market belongs to the vault's token**, both when you set the address and in the tests. One line is
   enough: `require(Fulcrum(fulcrum).loanTokenAddress() == token)`. See the Fix section.
2. **Test every market with a real deposit and a withdrawal**, also the ones that you don't use yet. This test would have
   failed on the first day.
3. **Never create shares when the vault has shares but almost no value.** Stop deposits in this state.
4. **Don't let strangers call `rebalance()`**, or check that the vault's value is the same before and after it.
5. **Close old contracts properly.** iEarn was replaced long before the attack, but its vaults still worked, and other pools
   still trusted them.

---

## Fix

**Ignore a Fulcrum venue that does not lend the vault's own token.** yUSDT's `fulcrum` address points at bZx iUSDC, a USDC market, in a USDT vault. `balanceFulcrum()` now returns 0 unless `Fulcrum(fulcrum).loanTokenAddress() == token`, and the internal `_balanceFulcrum()` returns `balanceFulcrum()`, so every read of the Fulcrum position goes through the same check. Nothing else changes: no storage, constructor or external-interface change (one getter is added to the local `Fulcrum` interface), and the patched runtime is 24,303 bytes, still under the EIP-170 limit.

```diff
     function assetBalanceOf(address _owner) external view returns (uint256 balance);
+    function loanTokenAddress() external view returns (address);
 }
 ...
   function balanceFulcrum() public view returns (uint256) {
+    if (Fulcrum(fulcrum).loanTokenAddress() != token) return 0; // only a venue that lends `token` is part of the pool
     return IERC20(fulcrum).balanceOf(address(this));
   }
 ...
   function _balanceFulcrum() internal view returns (uint256) {
-    return IERC20(fulcrum).balanceOf(address(this));
+    return balanceFulcrum(); // the same check: only a venue that lends `token` is part of the pool
   }
```

**Why it stops the exploit.** The attack relies on the vault valuing iUSDC as if it were USDT. After the donation, `getPricePerFullShare()` → `calcPoolValueInToken()` → `balanceFulcrumInToken()` now gets 0 from `balanceFulcrum()`, so the share price stays at **1.0918** instead of jumping to **1.2618**. The attacker's withdrawal, sized as the vault's whole Aave + idle USDT divided by that price, asks for far more yUSDT than the ~824k shares its 900,000 USDT deposit bought, and `withdraw()` reverts with `insufficient balance`. The flash-loan transaction unwinds: the vault keeps its 832,327.32 USDT of value, the price per share is unchanged, and the later steps of the attack (burning the iUSDC into uncounted USDC in `rebalance()`, minting ~1.28 quadrillion yUSDT for 10,000 USDT from the emptied pool, draining the Curve Y pool) never happen. Profit: 0 USDC instead of 1,964,642.66 USDC.

**Provenance.** The root cause is a misconfiguration, as the post-mortems explain ([Halborn](https://www.halborn.com/blog/post/explained-the-yearn-finance-hack-april-2023); samczsun, PeckShield and SlowMist say the same): the immutable yUSDT contract's `fulcrum` was set to Fulcrum iUSDC instead of Fulcrum iUSDT, a copy-paste error present since deployment. Yearn shipped no code fix; the iEarn v1 vault was deprecated and immutable. The configuration fix would be `fulcrum = iUSDT`, but a patched runtime cannot change a stored address, so the code change here is ours: it removes the named cause by refusing to count a Fulcrum position in an asset other than `token`. The Aave V1 repayments only steer `recommend()`; they are not themselves the bug, and most of the profit comes from the yUSDT minted from the emptied pool and sold into the Curve Y pool, not from the inflated-price withdrawal alone; that withdrawal empties the vault's USDT and leaves only the iUSDC that `rebalance()` then burns.

**Verified with Foundry.** Patched source: [patch/src/yUSDT.sol](patch/src/yUSDT.sol) (diff: [patch/fix.diff](patch/fix.diff)); tests: [test/YearnFinance_patch.sol](test/YearnFinance_patch.sol). The ~33M-gas attack exceeds the fork block's 30M gas limit that forge 1.x applies by default, hence `--disable-block-gas-limit` (the original `testExploit` needs it too).

```bash
_shared/run_poc.sh 2023-04-YearnFinance_exp --disable-block-gas-limit -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_yUSDTInflatedAndCurveDrained` (control, original code) | PASS: price per share 1.2618 after the donation; yUSDT supply 762,337.68 → 1,279,040,996,067,904.10; attacker ends with 1,964,642.66 USDC and 1,780,391.61 DAI |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `insufficient balance`; price per share stays 1.0918; pool value 832,327.32 USDT, yUSDT supply and the Curve Y pool's yUSDT unchanged; attacker 0 USDC |
| `test_patched_donatedIUSDCDoesNotMovePrice` (functionality) | PASS: the patch leaves an honest vault's price unchanged; donating 966,138.13 iUSDC does not move it |
| `test_patched_depositWithdrawRoundTrip` (functionality) | PASS: a 100,000 USDT deposit mints 91,591.09 yUSDT and withdraws back 99,999.999999 USDT |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" jumps to `balanceFulcrum()` returning 0 for the iUSDC venue while the attacker reads the share price right after its donation.

## How to reproduce

The PoC lives in a standalone Foundry project:

```bash
_shared/run_poc.sh 2023-04-YearnFinance_exp --mt testExploit -vvvvv
```

- RPC: an **Ethereum mainnet archive** endpoint is required for the fork at block **17,036,774** (April 13, 2023). `foundry.toml` uses `https://ethereum-rpc.publicnode.com...`; pruned RPCs fail with `missing trie node`.
- Result: `[PASS] testExploit()`.

Expected tail (copied from [output.txt](output.txt)):

```
[PASS] testExploit() (gas: 33276456)
Logs:
  [INFO]  Before helping aaveV1 users repay their USDT debts, APR value: 3272452489817760
  [INFO]  After helping aaveV1 users repay their USDT debts, APR value: 0
  [INFO]  Transfer bZxUSDC, increase the price per share to: 1.261760812004316802
  [End]   Attacker USDC balance after exploit: 1964642.660229
  [End]   Attacker DAI balance after exploit: 1780391.608901518090374458
  [End]   Attacker YTUSD balance after exploit: 1369200.114625136402796880
Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*Reference: SlowMist Hacked — https://hacked.slowmist.io/ (Yearn / iEarn yToken, Ethereum, ~$11.5M, April 13 2023). cmichel: https://twitter.com/cmichelio/status/1646422861219807233.*
