# SVT Exploit — Pool Fills Whole Trades at the Pre-Trade Spot Price

> **Vulnerability classes:** vuln/logic/price-calculation

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many unrelated PoCs
> that do not whole-compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> **Caveat — unverified victim:** the SVT token and the SVT trading pool are **unverified
> on BscScan**, so no Solidity source could be downloaded for them. The only verified
> sources present are the DODO flash-loan provider ([DPPOracle.sol](sources/DPPOracle_FeAFe2/DPPOracle.sol))
> and BUSD ([BEP20USDT.sol](sources/BEP20USDT_55d398/BEP20USDT.sol)). The victim's bug is
> therefore reconstructed from the pool's deployed bytecode (the opcodes that `buy()` and `sell()`
> execute) and from the trace, not from its source.

---

## Key info

| | |
|---|---|
| **Loss** | **≈ 397,782 BUSD** profit to the attacker, drained from the SVT/BUSD pool's BUSD reserve |
| **Vulnerable contract** | SVT trading pool — [`0x2120F8F305347b6aA5E5dBB347230a8234EB3379`](https://bscscan.com/address/0x2120F8F305347b6aA5E5dBB347230a8234EB3379) (unverified) |
| **Victim token** | SVT — [`0x657334B4FF7bDC4143941B1F94301f37659c6281`](https://bscscan.com/address/0x657334B4FF7bDC4143941B1F94301f37659c6281) (unverified) |
| **Quote asset / loan** | BUSD-T (BSC-USD) — [`0x55d398326f99059fF775485246999027B3197955`](https://bscscan.com/address/0x55d398326f99059fF775485246999027B3197955) |
| **Flash-loan source** | DODO DPPOracle (D3MM) — [`0xFeAFe253802b77456B4627F8c2306a9CeBb5d681`](https://bscscan.com/address/0xFeAFe253802b77456B4627F8c2306a9CeBb5d681) |
| **Tax / treasury sink** | `0xF037A9F7e7eE68A011AB3E4FA8667DD350370B04` (receives SVT + BUSD "fees") |
| **Attack tx** | [`0xf2a0c957fef493af44f55b201fbc6d82db2e4a045c5c856bfe3d8cb80fa30c12`](https://bscscan.com/tx/0xf2a0c957fef493af44f55b201fbc6d82db2e4a045c5c856bfe3d8cb80fa30c12) |
| **Chain / fork block / date** | BSC / 31,178,238 (PoC forks block − 1 = 31,178,237) / Aug 2023 |
| **Compiler (provider)** | DPPOracle v0.6.9 (opt 1/200); BUSD v0.5.16; PoC under Solc 0.8.34 |
| **Bug class** | No price impact — `buy()` and `sell()` price the whole trade at the ratio of the two balances *before* the trade |
| **Analysis ref** | https://twitter.com/Phalcon_xyz/status/1695285435671392504 |

---

## TL;DR

The SVT pool at `0x2120…` is a custom AMM exposing `buy(uint256 busdAmount)` and
`sell(uint256 svtAmount)`. Both use the same formula: **price = BUSD balance ÷ SVT balance**, read
before the trade, applied to the whole amount. A trade moves the price for the *next* trade, but never
for itself. So one trade can push the price up, and the next can sell everything at that new price. The
attacker:

1. Flash-borrows **600,296.10 BUSD** from DODO's DPPOracle (`flashLoan`).
2. **Buys SVT twice** with ~300,148 BUSD each, at **0.0543** and then **0.1968 BUSD/SVT**, acquiring
   **6,946,871 SVT**. The two buys lift the price to **0.4201**.
3. **Sells SVT twice** (`sell(1,502,483)` at **0.4201**, then `sell(3,375,520)` at **0.1416**), receiving
   **998,078.59 BUSD** after the pool's 10% sell fee.
4. Repays the 600,296.10 BUSD flash loan.

Net: **+397,782.49 BUSD**, taken straight out of the pool's BUSD reserve. The pool's
constant-product invariant `k = reserveSVT · reserveBUSD` visibly collapses from
**5.00e12 → 1.70e10** across the four trades — that leakage *is* the stolen value.

---

## Background — the actors

- **DODO DPPOracle (D3MM, `0xFeAFe…`)** is an unrelated, healthy DODO Private Pool. The attacker
  only uses it as a **fee-free flash-loan tap**: `flashLoan()` hands out the requested BUSD,
  calls back `DPPFlashLoanCall`, and at the end requires the borrowed amount be returned
  ([DPPOracle.sol:1195-1278](sources/DPPOracle_FeAFe2/DPPOracle.sol#L1195-L1278)). DODO is not the
  victim; it is the lender.
- **SVT token (`0x6573…`)** is the token being traded. The fees seen in the trace are not a token tax:
  the **pool** sends them. It keeps 1.5% of the BUSD on a buy and 10% of the BUSD on a sell for the
  treasury `0xF037…`, and also sends half of every sold SVT amount there.
- **SVT pool (`0x2120…`)** is the victim. It holds the SVT and BUSD reserves and implements the
  `buy`/`sell` pricing with no price impact.

### On-chain pool state at the fork block (read from the trace)

| Reserve | Amount |
|---|---:|
| SVT held by the pool (before first buy) | **9,594,718.10 SVT** |
| BUSD held by the pool (before first buy) | **521,020.64 BUSD** |
| Implied mid-price (BUSD/SVT) | **≈ 0.0543** |
| Constant product `k` (start) | **≈ 5.00 × 10¹²** |

---

## The "vulnerable code"

The SVT pool is unverified, so the exact Solidity is unavailable. The executed bytecode shows the
arithmetic, which comes down to this:

```solidity
// Rebuilt from the bytecode of 0x2120…; names are ours
function buy(uint256 amount) external {
    uint256 price = BUSD.balanceOf(address(this)) * 1e18 / SVT.balanceOf(address(this)); // before the trade
    BUSD.transferFrom(msg.sender, address(this), amount);
    uint256 fee = amount * 15 / 1000;                       // 1.5% to the treasury
    BUSD.transfer(treasury, fee);
    SVT.transfer(msg.sender, (amount - fee) * 1e18 / price); // ⚠️ whole trade at the old price
}

function sell(uint256 amount) external {
    uint256 price = BUSD.balanceOf(address(this)) * 1e18 / SVT.balanceOf(address(this)); // before the trade
    SVT.transferFrom(msg.sender, address(this), amount);
    uint256 out = amount * price / 1e18;                    // ⚠️ whole trade at the old price
    // 10% of `out` goes to the treasury, 90% to the caller; half of the sold SVT goes to the treasury
}
```

The order of the calls is simplified; the prices match the trace exactly. For example, buy #1:
(300,148.06 − 1.5%) ÷ 0.054303 = **5,444,387.82 SVT**.

A constant-product pool would quote `out = reserveOut * in / (reserveIn + in)`. The `+ in` in the
divisor is the price impact, and this pool leaves it out. For buy #1 the difference is large: a
constant-product pool would have paid out about 3.47M SVT, not 5.44M. The product `k` of the
reserves therefore **falls on every trade**:

| State (from `balanceOf` reads in [output.txt](output.txt)) | reserve SVT | reserve BUSD | price BUSD/SVT | product `k` |
|---|---:|---:|---:|---:|
| before `buy #1` | 9,594,718 | 521,021 | 0.0543 | **5.00e12** |
| before `buy #2` | 4,150,330 | 816,666 | 0.1968 | 3.39e12 |
| before `sell #1` | 2,647,847 | 1,112,312 | 0.4201 | 2.95e12 |
| before `sell #2` | 3,399,089 | 481,146 | 0.1416 | 1.64e12 |
| after `sell #2` | 5,086,849 | 3,336 | 0.0007 | **1.70e10** |

For contrast, the **lender** behaves correctly: DODO's flashLoan enforces repayment with the
standard balance check
([DPPOracle.sol:1208-1215](sources/DPPOracle_FeAFe2/DPPOracle.sol#L1208-L1215)):

```solidity
uint256 baseBalance  = _BASE_TOKEN_.balanceOf(address(this));
uint256 quoteBalance = _QUOTE_TOKEN_.balanceOf(address(this));
// no input -> pure loss
require(
    baseBalance >= _BASE_RESERVE_ || quoteBalance >= _QUOTE_RESERVE_,
    "FLASH_LOAN_FAILED"
);
```

---

## Root cause

**`buy()` and `sell()` price the whole trade at the balance ratio from before the trade, so a trade
never pays for the price move it causes.**

The two functions are consistent with each other: at the same balances they quote the same price. The
problem is that large trades get that price for their full size:

1. **Buying is too cheap.** Buy #1 takes 57% of the pool's SVT and pays the starting price, 0.0543, for
   all of it. The price then jumps to 0.1968, but only for the next trade.
2. **Selling is too generous.** After the two buys the price is 0.4201. Sell #1 is filled at 0.4201 for
   its full 1.5M SVT, although that sale alone cuts the price to 0.1416.
3. **No invariant check.** The pool never compares `reserveSVT · reserveBUSD` before and after a trade,
   so nothing stops the product from falling.
4. **Open entry points and free capital.** Anyone can call `buy()` and `sell()`, and a flash loan from an
   unrelated pool (DODO) supplies the 600k BUSD.

The pool's own fees (1.5% on buys, 10% on sells) are **not a defense**: the price moves by a factor of
almost eight during the attack, far more than the fees take back. The fees also leave the pool, so they
reduce its reserves further.

---

## Preconditions

- The SVT pool holds meaningful BUSD reserves (here **521,021 BUSD** initially, rising to over
  **1.1M BUSD** mid-attack as the attacker's buy-side BUSD is added before being pulled back out).
- `buy()` / `sell()` are open to any caller (they are — the PoC calls them directly).
- Access to atomic working capital. The attacker uses a **fee-free DODO flash loan** of
  **600,296.10 BUSD**; any flash-loan source of BUSD would do. The whole attack is one transaction,
  so no own capital and no price-risk exposure.

---

## Step-by-step attack walkthrough (with on-chain numbers from the trace)

The pool's `token0 = SVT`, `token1 = BUSD`. All figures are taken directly from `balanceOf`
reads and `Transfer` events in [output.txt](output.txt).

| # | Step (trace line) | reserve SVT | reserve BUSD | Attacker BUSD Δ | Effect |
|---|---|---:|---:|---:|---|
| 0 | **Flash loan** — `D3MM.flashLoan(0, 600,296.10 BUSD)` → attacker ([output.txt:1587-1593](output.txt)) | 9,594,718 | 521,021 | +600,296.10 | Working capital acquired (must be repaid). |
| 1 | **buy #1** — `pool.buy(300,148.06 BUSD)` ([:1597-1624](output.txt)). Pays 300,148.06 BUSD, receives **5,444,387.82 SVT** (0.0551 including the fee) | 4,150,330 | 816,666 | −300,148.06 | Bought 56.7% of pool SVT for 57.6% of pool BUSD — all of it at the starting price. |
| 2 | **buy #2** — `pool.buy(300,148.06 BUSD)` ([:1627-1654](output.txt)). Pays 300,148.06 BUSD, receives **1,502,483.44 SVT** (0.1998 including the fee) | 2,647,847 | 1,112,312 | −300,148.06 | Now holds **6,946,871 SVT**; pool BUSD reserve inflated to 1.11M. |
| 3 | **sell #1** — `pool.sell(1,502,483.44 SVT)` ([:1661-1697](output.txt)). Receives **568,049.38 BUSD** (0.3781 after the 10% fee) | 3,399,089 | 481,146 | +568,049.38 | Sells back at ~6.8× the first buy price; pulls 568k BUSD out. The pool also sends 751,241 SVT and 63,116 BUSD to `0xF037`. |
| 4 | **sell #2** — `pool.sell(3,375,520.45 SVT)` ([:1700-1736](output.txt)). Receives **430,029.21 BUSD** (0.1274 after the 10% fee) | 5,086,849 | 3,336 | +430,029.21 | Pulls another 430k BUSD. The pool also sends 1,687,760 SVT and 47,781 BUSD to `0xF037`. |
| 5 | **Repay** — `transfer(D3MM, 600,296.10 BUSD)` ([:1737-1742](output.txt)) | — | — | −600,296.10 | Flash loan returned; DODO whole. |
| 6 | **End** — attacker BUSD balance ([:1754-1756](output.txt)) | — | — | **397,782.49** | Net profit. |

Note: the attacker does **not** sell all 6,946,871 SVT — the PoC sells `svtBalance2`
(1,502,483) then 62% of the remaining balance (3,375,520), leaving ~2.07M SVT in hand. It is still
hugely profitable because **every trade was filled at the price from before it.**

### Why each magic number

- **`flash_amount = 600,296.10 BUSD`** — the entire BUSD balance of the DODO DPPOracle at the
  fork block (read via `BUSD.balanceOf(dodo)` in [SVT_exp.sol:36](test/SVT_exp.sol#L36)); simply
  "borrow everything available" to maximize the trade size.
- **Two `buy(amount/2)` calls** — both halves are needed
  ([SVT_exp.sol:45-47](test/SVT_exp.sol#L45-L47)): the first buys the bulk of the SVT at the starting
  price, and the second mainly pushes the price up further, from 0.1968 to 0.4201, before the sales.
- **`sell(svtBalance2)` then `sell(62% of balance)`** ([SVT_exp.sol:52-53](test/SVT_exp.sol#L52-L53))
  — the 62% is close to
  the largest second sale the pool can still pay for. At a price of balance ÷ balance, selling as much
  SVT as the pool holds would take all of its BUSD, and the pool holds 3.40M SVT at that point.

---

## Profit / loss accounting (BUSD)

| Direction | Amount (BUSD) |
|---|---:|
| Borrowed (flash loan) | 600,296.10 |
| Spent — buy #1 | 300,148.06 |
| Spent — buy #2 | 300,148.06 |
| **Total spent on buys** | **600,296.11** |
| Received — sell #1 | 568,049.38 |
| Received — sell #2 | 430,029.21 |
| **Total received from sells** | **998,078.59** |
| Net from trades (received − spent) | +397,782.48 |
| Flash loan repaid | −600,296.10 |
| **Final attacker BUSD (profit)** | **397,782.49** |

The profit equals the net trade gain to the wei — the attacker walked off with ~397.8k BUSD of the
pool's quote reserve, funded entirely by a flash loan that left DODO whole.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as "Attacker contract"
    participant D as "DODO DPPOracle (D3MM)"
    participant P as "SVT pool (0x2120)"
    participant T as "SVT token (0x6573)"
    participant F as "Treasury 0xF037"

    Note over P: "Initial reserves<br/>9,594,718 SVT / 521,021 BUSD<br/>k ≈ 5.00e12"

    rect rgb(227,242,253)
    Note over A,D: "Step 0 — free working capital"
    A->>D: "flashLoan(0, 600,296.10 BUSD)"
    D-->>A: "600,296.10 BUSD"
    D->>A: "DPPFlashLoanCall(...)"
    end

    rect rgb(255,243,224)
    Note over A,P: "Steps 1-2 — buy, pushing the price up"
    A->>P: "buy(300,148.06 BUSD)"
    P-->>A: "5,444,387.82 SVT  (@0.0551)"
    A->>P: "buy(300,148.06 BUSD)"
    P-->>A: "1,502,483.44 SVT  (@0.1998)"
    Note over P: "2,647,847 SVT / 1,112,312 BUSD"
    end

    rect rgb(255,235,238)
    Note over A,F: "Steps 3-4 — sell at the raised price (drain)"
    A->>P: "sell(1,502,483.44 SVT)"
    P-->>A: "568,049.38 BUSD  (@0.3781)"
    P-->>F: "fee: 751,241 SVT + 63,116 BUSD"
    A->>P: "sell(3,375,520.45 SVT)"
    P-->>A: "430,029.21 BUSD  (@0.1274)"
    P-->>F: "fee: 1,687,760 SVT + 47,781 BUSD"
    Note over P: "5,086,849 SVT / 3,336 BUSD<br/>k ≈ 1.70e10"
    end

    rect rgb(232,245,233)
    Note over A,D: "Step 5 — repay, keep the rest"
    A->>D: "transfer(600,296.10 BUSD)"
    end
    Note over A: "Net +397,782.49 BUSD"
```

### Pool state evolution (constant product collapses)

```mermaid
flowchart TD
    S0["Stage 0 - Initial<br/>SVT 9,594,718 | BUSD 521,021<br/>k = 5.00e12"]
    S1["Stage 1 - After buy #1<br/>SVT 4,150,330 | BUSD 816,666<br/>(-5.44M SVT out, +300k BUSD in)<br/>k = 3.39e12"]
    S2["Stage 2 - After buy #2<br/>SVT 2,647,847 | BUSD 1,112,312<br/>(-1.50M SVT out, +300k BUSD in)<br/>k = 2.95e12"]
    S3["Stage 3 - After sell #1<br/>SVT 3,399,089 | BUSD 481,146<br/>(+SVT in, -568k BUSD out)<br/>k = 1.64e12"]
    S4["Stage 4 - After sell #2<br/>SVT 5,086,849 | BUSD 3,336<br/>k = 1.70e10"]

    S0 -->|"buy, all filled at 0.0543"| S1
    S1 -->|"buy, all filled at 0.1968"| S2
    S2 -->|"sell, all filled at 0.4201"| S3
    S3 -->|"sell, all filled at 0.1416"| S4

    style S0 fill:#c8e6c9,stroke:#2e7d32
    style S3 fill:#ffe0b2,stroke:#ef6c00
    style S4 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

### The flaw: a trade never pays for its own price move

```mermaid
flowchart TD
    T(["buy(amount) or sell(amount)"]) --> R["price = BUSD balance / SVT balance<br/>(before the trade)"]
    R --> Q{"Does the quote include<br/>the trade's own size?"}
    Q -- "NO (this pool)" --> F["whole amount filled at the old price"]
    F --> N["balances change, price moves<br/>for the NEXT trade only"]
    N --> D(["buy, buy, sell, sell:<br/>+397,782 BUSD"])
    Q -. "YES: reserveOut * in / (reserveIn + in)" .-> S(["buying and selling back<br/>never returns more than it cost"])

    style F fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style D fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Q fill:#fff3e0,stroke:#ef6c00
    style S fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Quote with the trade's own size included.** Replace `in * price` with the constant-product formula
   `out = reserveOut * in / (reserveIn + in)` in both `buy()` and `sell()`, after fees. A trade then pays
   for the price move it causes, and buying and selling back can no longer return more than it cost.
2. **Check the invariant after every trade.** Assert `reserveSVT · reserveBUSD ≥ k_before` at the end of
   both functions. This check alone would have reverted the first buy.
3. **Re-sync reserves from real balances and validate them.** After pulling tokens in and pushing
   tokens out, recompute reserves from `balanceOf` and revert if the post-trade invariant is
   violated (the pattern DODO itself uses in `_sync()` /
   [flashLoan repayment check](sources/DPPOracle_FeAFe2/DPPOracle.sol#L1208-L1215)).
4. **Add slippage / per-trade size caps.** A single trade that moves a reserve by tens of percent
   (here ~57% of SVT in one buy) should be bounded or revert, limiting any residual mispricing.
5. **Do not rely on fees as economic protection.** The 1.5% and 10% fees leave the pool and are much
   smaller than the price move. Security must come from the invariant, not from a fee.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many
unrelated PoCs that fail to compile under a whole-project `forge build`):

```bash
_shared/run_poc.sh 2023-08-SVT_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 31,178,237). Public pruning nodes will
  fail with `header not found` / `missing trie node`.
- The SVT pool and token are unverified, so the trace shows them only by address; the exploit is
  fully observable through reserve reads and `Transfer` events.

Expected tail:

```
Ran 1 test for test/SVT_exp.sol:ContractTest
[PASS] testExploit() (gas: 444795)
Logs:
  1502483441628337913437563
  5444387820287775099483383
  [End] Attacker BUSD balance after exploit: 397782.487378557372144034

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*References: Phalcon analysis — https://twitter.com/Phalcon_xyz/status/1695285435671392504 ·
DeFiHackLabs (SVT, BSC, Aug 2023).*
