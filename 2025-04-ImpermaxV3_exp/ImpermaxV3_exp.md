# Impermax V3 Exploit — The Attacker Paid Trading Fees to Themselves and Used Them as Collateral

> **Vulnerability classes:** vuln/oracle/missing-validation · vuln/logic/incorrect-accounting · vuln/defi/flash-loan-attack

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo does not whole-compile,
> so this PoC was extracted into a standalone project).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable sources: [ImpermaxV3Collateral.sol](sources/ImpermaxV3Collateral_c1D49f/ImpermaxV3Collateral.sol),
> [ImpermaxV3Borrowable.sol](sources/ImpermaxV3Borrowable_5d93f2/ImpermaxV3Borrowable.sol),
> [TokenizedUniswapV3Position.sol](sources/TokenizedUniswapV3Position_a68F60/TokenizedUniswapV3Position.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~$300k total (per QuillAudits / SlowMist). This single reproduced run nets **34.60 WETH ≈ $62.6k** from the WETH pool (the live attack repeated/scaled the same primitive across pools). |
| **Vulnerable contract** | `TokenizedUniswapV3Position` — [`0xa68F6075ae62eBD514d1600cb5035fa0E2210ef8`](https://basescan.org/address/0xa68F6075ae62eBD514d1600cb5035fa0E2210ef8) (`getPositionData`) |
| **Victim pool** | Impermax V3 WETH/USDC lending market on Uniswap V3 WETH/USDC 0.002% pool ([`0x1C450D7d1FD98A0b04E30deCFc83497b33A4F608`](https://basescan.org/address/0x1C450D7d1FD98A0b04E30deCFc83497b33A4F608)) |
| **Other contracts** | `ImpermaxV3Collateral` — [`0xc1D49fa32d150B31C4a5bf1Cbf23Cf7Ac99eaF7d`](https://basescan.org/address/0xc1D49fa32d150B31C4a5bf1Cbf23Cf7Ac99eaF7d#code); WETH lending pool `ImpermaxV3Borrowable` — [`0x5d93f216f17c225a8B5fFA34e74B7133436281eE`](https://basescan.org/address/0x5d93f216f17c225a8B5fFA34e74B7133436281eE#code) |
| **Attacker EOA** | [`0xe3223f7e3343c2c8079f261d59ee1e513086c7c3`](https://basescan.org/address/0xe3223f7e3343c2c8079f261d59ee1e513086c7c3) |
| **Attack contract** | [`0x98e938899902217465f17cf0b76d12b3dca8ce1b`](https://basescan.org/address/0x98e938899902217465f17cf0b76d12b3dca8ce1b) |
| **Attack tx** | [`0xde903046b5cdf27a5391b771f41e645e9cc670b649f7b87b1524fc4076f45983`](https://basescan.org/tx/0xde903046b5cdf27a5391b771f41e645e9cc670b649f7b87b1524fc4076f45983) |
| **Chain / block / date** | Base / 29,437,439 / 26 April 2025, 10:43 UTC |
| **Compiler** | Solidity v0.5.16, optimizer 999,999 runs |
| **Bug class** | Collateral that the borrower can create for free: uncollected Uniswap V3 fees are counted at their full value |

---

## TL;DR

Impermax accepted Uniswap V3 positions as collateral and counted their uncollected trading fees as money. The attacker owned almost all liquidity of a small Uniswap pool. They traded there 200 times, so they paid the fees to themselves. On paper their collateral grew by 388,058 USDC, but they lost almost nothing. They borrowed 201.6 WETH against it, then made this fee money nearly worthless as collateral, and the protocol erased most of their debt.

1. The attacker puts a position into an almost empty WETH/USDC pool. It is worth about **60 WETH** at the real price
   ([output.txt:138](output.txt)).
2. They swap 19.4M USDC back and forth 100 times. The fees go to the only liquidity provider: the attacker. The position now
   shows **388,058.87 USDC** of uncollected fees, worth about 214 WETH ([output.txt:6048](output.txt)).
3. They deposit 167 WETH as a lender and borrow all **201.6 WETH** of the lending pool
   ([output.txt:6063](output.txt), [output.txt:6080](output.txt)).
4. They call `reinvest()`. The fees become a part of the position. At the real price this part is worth only about
   **1.2 WETH** ([output.txt:6229](output.txt)). The loan is now bad debt.
5. They call `restructureBadDebt()`. The debt falls from 201.6 to **60.09 WETH** ([output.txt:6318-6323](output.txt)).
6. They repay 60.09 WETH, take back the position with all fees, and withdraw what they can as a lender. The lending pool has lost
   its 34.6 WETH.

---

## Background — what Impermax V3 does

Impermax lets you borrow against a Uniswap V3 position. Three contracts matter here:

- **`TokenizedUniswapV3Position`** holds the position and says what it is worth. It uses a Chainlink price, not the price of
  the Uniswap pool. This part is good.
- **`ImpermaxV3Collateral`** decides if you may borrow, and what happens to bad debt.
- **`ImpermaxV3Borrowable`** is the lending pool. Lenders deposit WETH here.

Two public functions are important:

- **`reinvest()`** takes the uncollected fees and adds them to the position.
- **`restructureBadDebt()`** is for loans that can never be repaid in full. It cuts the debt to the value of the collateral.
  The lenders carry the loss.

A Uniswap V3 position works only in a price range. Outside this range it holds only one of the two tokens. The attacker's range
was far above the real price. At the real price the position was 100% WETH.

---

## The vulnerable code

### 1. Uncollected fees are counted as collateral

```solidity
(uint256 feeCollectedX, uint256 feeCollectedY) = _getFeeCollected(position, pool);
...
uint256 feeCollectedWeightedX = feeCollectedX.mul(FEE_COLLECTED_WEIGHT).div(1e18);   // 95%
uint256 feeCollectedWeightedY = feeCollectedY.mul(FEE_COLLECTED_WEIGHT).div(1e18);

realXYs.lowestPrice.realX += feeCollectedWeightedX;     // ⚠️ the borrower can create these fees
realXYs.lowestPrice.realY += feeCollectedWeightedY;
```
([TokenizedUniswapV3Position.sol:1391-1418](sources/TokenizedUniswapV3Position_a68F60/TokenizedUniswapV3Position.sol#L1391-L1418))

### 2. `canBorrow` trusts these numbers

```solidity
CollateralMath.PositionObject memory positionObject = _getPositionObjectAmounts(tokenId, debtX, debtY);
return !positionObject.isLiquidatable();
```
([ImpermaxV3Collateral.sol:969-980](sources/ImpermaxV3Collateral_c1D49f/ImpermaxV3Collateral.sol#L969-L980))

### 3. Bad debt is erased

```solidity
function restructureBadDebt(uint tokenId) external nonReentrant {
    uint postLiquidationCollateralRatio = positionObject.getPostLiquidationCollateralRatio();
    require(postLiquidationCollateralRatio < 1e18, "ImpermaxV3Collateral: NOT_UNDERWATER");
    IBorrowable(borrowable0).restructureDebt(tokenId, postLiquidationCollateralRatio);
```
([ImpermaxV3Collateral.sol:982-992](sources/ImpermaxV3Collateral_c1D49f/ImpermaxV3Collateral.sol#L982-L992))

---

## Root cause — why it was possible

**The borrower could create collateral for free.** In a normal pool, trading fees go to many liquidity providers, so it is
expensive to create them. In this pool the attacker owned more than 99.99% of the liquidity
([output.txt:138](output.txt), [output.txt:5779](output.txt)). Each trade cost 0.02%, and the attacker received it back.

**The same fees had two different values.**

| | Fees not collected | After `reinvest()` |
|---|---:|---:|
| What it is | 388,058.87 USDC | a slightly bigger position |
| Value for Impermax, at the real price | about 214 WETH | about **1.2 WETH** |

`reinvest()` works with the price of the Uniswap pool. The attacker had moved this price extremely far away. At this
price, 388,058 USDC buy only a very small addition to the position. Impermax values it at the real price and sees almost
nothing.

So the loan looked safe, and one call later it was bad debt. The money wasn't lost: at the end the attacker closed the
position in the same strange pool and got their USDC back.

### What is not the cause

- **`restructureBadDebt()` is public.** It does what it was built for: it recognizes a loss that already exists. Without the
  fee collateral, the attacker could never borrow so much.
- **The attacker was both a lender and a borrower.** They deposited 167 WETH only to make the loan big enough to become bad debt.
  As a lender they lost about 107 WETH, as a borrower they won 141.5 WETH. The difference, 34.6 WETH, came from the other lenders.
- **The price oracle.** The Chainlink price was correct during the whole attack.

---

## Preconditions

- A Uniswap V3 pool that Impermax accepts and where one person can own almost all liquidity. The 0.002% pool was nearly empty.
- A flash loan. The attacker used 10,545 WETH and 22.5M USDC from Morpho, without a fee.
- WETH in the lending pool.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Amount | Trace |
|---|---|---:|---|
| 1 | Two flash loans | 10,544.81 WETH, 22,539,727.99 USDC | [output.txt:21](output.txt), [output.txt:37](output.txt) |
| 2 | Move the price of the empty pool far away | 1,000 USDC | [output.txt:73](output.txt) |
| 3 | Create the position and give it to Impermax as collateral | number 255 | [output.txt:138-192](output.txt) |
| 4 | Swap 100 times in both directions | 19.4M USDC each time | [output.txt:5779-5809](output.txt) |
| 5 | The value of the position with 95% of the fees | 60.12 WETH + 368,655.93 USDC | [output.txt:6048](output.txt) |
| 6 | Deposit WETH as a lender | 166.988 WETH | [output.txt:6063](output.txt) |
| 7 | Borrow everything | 201.595 WETH | [output.txt:6080-6147](output.txt) |
| 8 | `reinvest()`: the fees go into the position | 388,058.87 USDC | [output.txt:6187-6229](output.txt) |
| 9 | `restructureBadDebt()`: only 29.8% of the debt stays | 201.595 → 60.090 WETH | [output.txt:6257-6323](output.txt) |
| 10 | Repay the rest | 60.090 WETH | [output.txt:6324](output.txt) |
| 11 | Close the position | 0.27 WETH + 20,388,137 USDC | [output.txt:6412](output.txt) |
| 12 | Withdraw as a lender: all WETH that is there | 60.090 WETH | [output.txt:6501](output.txt) |

### Borrowable WETH accounting (the core of the theft)

| Lending pool | WETH |
|---|---:|
| Before the attack | 34.607 |
| Deposit of the attacker | +166.988 |
| Loan | −201.595 |
| Repayment | +60.090 |
| Withdrawal | −60.090 |
| **After the attack** | **0.000** |

### Profit accounting

| Asset | Profit |
|---|---:|
| WETH | **34.5965** |
| USDC | 0.02 |

At $1,809.69 per WETH this is about **$62,600**. The whole incident cost about $300K, because the attacker used the same trick
on more pools.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant U as Uniswap pool (0.002%)
    participant N as Position contract
    participant I as Impermax

    A->>U: add almost all liquidity
    A->>I: position as collateral
    loop 100 times
        A->>U: swap 19.4M USDC there and back
        U-->>N: fees for the attacker's position
    end
    rect rgb(255,235,238)
    I->>N: what is the position worth?
    N-->>I: 60 WETH + 368,656 USDC of fees
    I-->>A: lend 201.6 WETH
    end
    A->>N: reinvest(): the fees count as 1.2 WETH now
    A->>I: restructureBadDebt()
    I->>I: debt 201.6 → 60.09 WETH
    A->>I: repay 60.09 WETH
    I-->>A: position with all fees
```

### The value of the collateral

```mermaid
flowchart LR
    S["Position<br/>60 WETH"] --> F["After 200 swaps<br/>60 WETH + 214 WETH of fees"]
    F --> L["Loan: 201.6 WETH"]
    L --> R["After reinvest()<br/>61 WETH"]
    R --> D["Bad debt<br/>141.5 WETH erased"]

    style F fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style D fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Why each magic number

- **19.4M USDC per swap, 100 pairs.** The fee is 0.02%. 19.4M × 100 × 0.02% = 388,000 USDC of fees.
- **Range −196216 to −102028.** The real price is at about −201,300, below this range. So the position is pure WETH for
  Impermax. The first swap moves the pool to −102035, the other end of the range ([output.txt:73](output.txt)).
- **166.988 WETH as a lender.** With this deposit the pool has 201.6 WETH to lend. The pool's own 34.6 WETH would not be
  enough: such a loan is smaller than the 60 WETH of real collateral and never becomes bad debt.
- **0.298.** The protocol calculates this number: the collateral divided by the debt.

---

## Remediation

1. **Don't count uncollected fees as collateral.** Impermax did this after the attack.
2. **Never accept value that the borrower can create.** Fees, rewards and donations in a small pool belong to this group.
3. **Accept only pools with enough liquidity from other people.** In an empty pool, one user controls the price and the fees.
4. **Check the loan again after `reinvest()`.** A public function should not turn a safe loan into bad debt.
5. **Don't allow borrowing and `restructureBadDebt()` in one block.** Real bad debt doesn't appear in the same transaction as the
   loan.

---

## Fix

**Stop counting uncollected Uniswap V3 fees as collateral.** `TokenizedUniswapV3Position.getPositionData()`
now returns only what the position's liquidity is worth at the lowest, current and highest price. It
no longer adds the uncollected fees (100% at the oracle price, 95% at the two safety-margin prices),
and the `burn(0)` / fee read that only fed that addition goes too. This is the end state Impermax
gave `getPositionData()` after the incident in
[impermax-v3-core](https://github.com/Impermax-Finance/impermax-v3-core): commit
[`baa5e5e`](https://github.com/Impermax-Finance/impermax-v3-core/commit/baa5e5e763becb7291126826eac910241d22f3fd)
("Reduce FEE_COLLECTED_WEIGHT to 0"), commit
[`05f1369`](https://github.com/Impermax-Finance/impermax-v3-core/commit/05f1369acf1cc04b3c2b45efb89b84bdd333d108)
("Remove feeCollected from underwater math") and the fee-read cleanup in
[`bcb1106`](https://github.com/Impermax-Finance/impermax-v3-core/commit/bcb110684630380b9e9ff43876a1823054375250).
Nothing else changes: same storage layout, same interface (the unused `FEE_COLLECTED_WEIGHT` constant
stays), and fees are still paid to the owner when the position is redeemed.

```diff
 		Position memory position = positions[tokenId];
-		
-		// trigger update of fee growth
-		address pool = getPool(position.fee);
-		IUniswapV3Pool(pool).burn(position.tickLower, position.tickUpper, 0);
-		(uint256 feeCollectedX, uint256 feeCollectedY) = _getFeeCollected(position, pool);
 	
 		require(safetyMarginSqrt >= 1e18, "TokenizedUniswapV3Position: INVALID_SAFETY_MARGIN");
 		_requireOwned(tokenId);
@@
 		(realXYs.lowestPrice.realX, realXYs.lowestPrice.realY) = LiquidityAmounts.getAmountsForLiquidity(lowestPrice, pa, pb, position.liquidity);
 		(realXYs.currentPrice.realX, realXYs.currentPrice.realY) = LiquidityAmounts.getAmountsForLiquidity(currentPrice, pa, pb, position.liquidity);
 		(realXYs.highestPrice.realX, realXYs.highestPrice.realY) = LiquidityAmounts.getAmountsForLiquidity(highestPrice, pa, pb, position.liquidity);
-		
-		uint256 feeCollectedWeightedX = feeCollectedX.mul(FEE_COLLECTED_WEIGHT).div(1e18);
-		uint256 feeCollectedWeightedY = feeCollectedY.mul(FEE_COLLECTED_WEIGHT).div(1e18);
-		
-		realXYs.lowestPrice.realX += feeCollectedWeightedX;
-		realXYs.lowestPrice.realY += feeCollectedWeightedY; 
-		realXYs.currentPrice.realX += feeCollectedX;
-		realXYs.currentPrice.realY += feeCollectedY;
-		realXYs.highestPrice.realX += feeCollectedWeightedX;
-		realXYs.highestPrice.realY += feeCollectedWeightedY;
 	}
```

**Why it stops the exploit.** The self-restructure only pays because the attacker can first borrow
the whole pool against a position that is mostly wash-traded fees. Right before the borrow, the
position's liquidity is worth about 59.86 WETH and 0 USDC at the lowest safety-margin price. The
original code added about 368,656 USDC of fees to that (95% of roughly 388,000 USDC accrued by the
100 swap pairs), which is what let `canBorrow()` accept a 201.60 WETH loan. With the fees left out,
`canBorrow()` returns `false` and `borrow()` reverts with `ImpermaxV3Borrowable: INSUFFICIENT_LIQUIDITY`.
The revert unwinds the whole transaction: no loan, no `restructureBadDebt()`, and the WETH pool keeps
its 34.61 WETH and its debt book.

**Provenance.** Impermax's own changes to `TokenizedUniswapV3Position` after the incident (links
above). The same commit series also removed `reinvest()` and the stored unclaimed fees and added a
manual `claim()`; those are not needed to remove this cause and are left out. Third-party analyses
(Verichains, QuillAudits) name the same cause, uncollected fees valued as collateral. Applying the 95% weight to the current-price
amounts as well would not have stopped this run, because `canBorrow()` already checks the lowest and highest prices,
which carried the 95%-weighted fees. Impermax removed the fees at every price.

**Verified with Foundry.** The patched source ([patch/src/TokenizedUniswapV3Position.sol](patch/src/TokenizedUniswapV3Position.sol))
compiles with the on-chain contract's exact settings (solc 0.5.16, optimizer 999,999 runs; the
original source reproduces the deployed bytecode) and is etched over `TokenizedUniswapV3Position`
at the fork block ([patch/runtime/](patch/runtime/0xa68f6075ae62ebd514d1600cb5035fa0e2210ef8.hex)).
[test/ImpermaxV3_patch.sol](test/ImpermaxV3_patch.sol) runs the PoC's attack against both versions:

```bash
_shared/run_poc.sh 2025-04-ImpermaxV3_exp --match-path test/ImpermaxV3_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_selfRestructureDrainsPool` (control, original code) | PASS: attacker nets 34.596457749437561713 WETH; the pool's WETH goes from 34.607 to 0.0000002 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ImpermaxV3Borrowable: INSUFFICIENT_LIQUIDITY`; pool WETH (34.607) and `totalBorrows` unchanged, attacker holds 0 WETH |
| `test_patched_feesNoLongerBackTheLoan` (why) | PASS: after the same setup, lowest-price amounts are 60.117 WETH + 368,655.93 USDC on the original code (`canBorrow` = true for the whole pool) and 59.861 WETH + 0 USDC patched (`canBorrow` = false) |
| `test_patched_honestLpBorrowRepayRedeem` (functionality) | PASS: an LP posts a position worth 18.056 WETH, borrows 2 WETH, repays, and redeems the full 18.056 WETH |

**No in-browser replay.** This page has no EVM Playground, so there is no Patched mode to try here; the Foundry test above is what verifies the fix.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo does not
whole-compile under `forge test`):

```bash
_shared/run_poc.sh 2025-04-ImpermaxV3_exp -vvvvv
```

- RPC: a **Base archive** endpoint is required (fork block 29,437,438). `foundry.toml` uses
  `https://base.drpc.org`, which serves historical state at that block. The default Infura Base key in the
  shared template lacked Base access (HTTP 401) and the archive-less key returned `pruned history
  unavailable`, so drpc was substituted.
- Result: `[PASS] testExploit()` ending with `WETH balance: 34596457749437561713` (≈ 34.60 WETH) and
  `USDC balance: 20000` (dust).

Expected tail:

```
Ran 1 test for test/ImpermaxV3_exp.sol:ImpermaxV3_exp
[PASS] testExploit() (gas: 74742849)
Logs:
  redeemAmount:  60090323368960112162
  Current USDC balance:  22539728006604
  WETH balance:  34596457749437561713
  USDC balance:  20000

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*References: QuillAudits — "How Impermax V3 Lost $300K in a Flashloan Attack"
(https://medium.com/@quillaudits/how-impermax-v3-lost-300k-in-a-flashloan-attack-35b02d0cf152);
DeFiHackLabs PoC header.*
