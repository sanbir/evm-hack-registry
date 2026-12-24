# OpenLeverage Exploit — Liquidating a Tiny Loan Also Erases a 33 WBNB Margin Debt

> **Vulnerability classes:** vuln/reentrancy/cross-contract · vuln/logic/incorrect-accounting · vuln/logic/incorrect-order-of-operations

> **Reproduction status:** the PoC compiles and the **core exploit transaction (TX1: `marginTrade` + self-`liquidate`) executes successfully on a BSC archive fork**, but the test as written **reverts with `HI0`** in its *second* transaction. The revert is **not** a refutation of the bug — it is a Foundry `vm.rollFork` limitation: rolling the fork to a new block **discards the in-test state written in TX1**, so the attacker's simulated position no longer exists when TX2 runs. See [Live-trace section](#live-trace--what-actually-happened-on-the-fork) for the full analysis. Evidence tag: `[POC-FAIL]` (revert `HI0`) with `[CODE-TRACE]` of the vulnerable path against verified sources.
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [contracts_OPBorrowing.sol](sources/OPBorrowing_d3150b/contracts_OPBorrowing.sol).

---

## Key info

| | |
|---|---|
| **Loss** | About **$234,000** according to the PoC header. The PoC shows one market: **33.11 WBNB** of debt erased and 22,492 BUSDT paid out |
| **Vulnerable contract** | `OPBorrowing` (behind `OPBorrowingDelegator`) — [`0xF436F8FE7B26D87eb74e5446aCEc2e8aD4075E47`](https://bscscan.com/address/0xF436F8FE7B26D87eb74e5446aCEc2e8aD4075E47#code) · impl [`0xd3150b1242315e16845Fe21b536F53A82B6B85a5`](https://bscscan.com/address/0xd3150b1242315e16845Fe21b536F53A82B6B85a5#code) |
| **Second contract** | `OpenLevV1` (behind `OpenLevDelegator`) — [`0x6A75aC4b8d8E76d15502E69Be4cb6325422833B4`](https://bscscan.com/address/0x6A75aC4b8d8E76d15502E69Be4cb6325422833B4#code) · impl [`0x88a149aC891AF29e0b59616af8D146a58e17Fbc0`](https://bscscan.com/address/0x88a149aC891AF29e0b59616af8D146a58e17Fbc0#code). It calls a contract of the user's choice in the middle of a trade |
| **Victim** | The WBNB lending pool of market `24` — `0x7c5e04894410e98b1788fbdB181FfACbf8e60617` |
| **Attacker EOA** | [`0x5bb5b6d41c3e5e41d9b9ed33d12f1537a1293d5f`](https://bscscan.com/address/0x5bb5b6d41c3e5e41d9b9ed33d12f1537a1293d5f) |
| **Attack tx 1** | `0xf78a85eb32a193e3ed2e708803b57ea8ea22a7f25792851e3de2d7945e6d02d5` (open the trade, erase the debt) |
| **Attack tx 2** | `0x210071108f3e5cd24f49ef4b8bcdc11804984b0c0334e18a9a2cdb4cd5186067` (close the trade, take the money) |
| **Chain / block / date** | BSC / fork at block **37,470,328** (TX2 at 37,470,331) / **April 2024** |
| **Compiler** | PoC pragma `^0.8.10`; on-chain contracts Solidity 0.8.x |
| **Bug class** | Two products share one debt number per user, and a call in the middle of a trade gets past the check that keeps them apart |

---

## TL;DR

OpenLeverage had two products: margin trading and simple loans. Both used the same lending pool, and the pool stored one debt number for each user. The attacker opened a margin trade with 33 WBNB of debt and, in the middle of it, a tiny loan position. When the tiny position was liquidated, the protocol treated all 33 WBNB as its debt and erased it. The margin trade stayed open with no debt, so the attacker could close it and keep the money.

1. The attacker deposits 2,961 BUSDT and opens a margin trade. OpenLeverage borrows **33.13 WBNB** for them from the
   pool ([output.txt:271](output.txt), [output.txt:336](output.txt)).
2. The trade must swap the WBNB to BUSDT. The attacker chose the contract that does the swap, so their own code runs
   **before the trade is recorded** ([output.txt:399](output.txt)).
3. In this moment they deposit **1,000,000 wei of BUSDT** (almost nothing) in the loan product
   ([output.txt:443](output.txt)). A check should reject users who have an open margin trade. It finds none yet
   ([output.txt:447-449](output.txt)).
4. They liquidate their own tiny position. The protocol reads the user's debt from the pool: 33.13 WBNB
   ([output.txt:540-542](output.txt)). The collateral is worth nothing, so the pool **erases the debt** after a payment
   of 0.0148 WBNB from the insurance fund ([output.txt:658](output.txt)).
5. Three blocks later they close the margin trade. Debt: 0. They receive all **22,492 BUSDT**.

---

## Background — what OpenLeverage does

- **`OpenLevV1`** is for margin trading. It borrows a token for the user, swaps it and keeps the result as the user's
  position. To close the position, the user must repay the debt.
- **`OPBorrowing`** is for simple loans. The user deposits collateral and borrows the other token. If the collateral is
  worth too little, anyone with some xOLE tokens can liquidate the loan. If the collateral doesn't cover the debt, an
  insurance fund pays a part and the pool erases the rest.
- **The lending pool** gives the money for both. It has one number per user: how much this address owes.

The pool doesn't know which product the debt belongs to. So a user must never have both at the same time. The controller
has a check for this:

```solidity
function collBorrowAllowed(uint marketId, address borrower, bool collateralIndex) external view ... {
    Types.Trade memory trade = IOpenLev(openLev).activeTrades(borrower, uint16(marketId), collateralIndex);
    require(trade.held == 0, 'BMB');      // no open margin trade
    return true;
}
```
([contracts_ControllerV1.sol:159-163](sources/ControllerV1_bdc76c/contracts_ControllerV1.sol#L159-L163))

---

## The vulnerable code

### 1. `marginTrade` borrows first and records the trade last

```solidity
vars.sellPool.borrowBehalf(trader, borrow);                    // L125: the debt exists now
...
tv.newHeld = flashSell(..., dexData);                          // ⚠️ calls a contract that the user chose
...
trade.held = trade.held.add(tv.newHeld);                       // L162: the trade is recorded only here
```
([contracts_OpenLevV1.sol:119-165](sources/OpenLevV1_88a149/contracts_OpenLevV1.sol#L119-L165))

Between these lines the user has debt, but `trade.held` is still 0. `dexData` can select the 1inch router, and with it
the user can name any contract as the "executor" of the swap.

### 2. `borrow` in the loan product trusts the check

```solidity
controller.collBorrowAllowed(marketId, borrower, collateralIndex);   // ⚠️ passes: trade.held == 0
```
([contracts_OPBorrowing.sol:62-76](sources/OPBorrowing_d3150b/contracts_OPBorrowing.sol#L62-L76))

`OPBorrowing` has a reentrancy lock, and so does `OpenLevV1`. But each lock protects only its own contract.

### 3. `liquidate` takes the user's whole debt

`liquidate` reads the debt with `borrowBalanceCurrent(borrower)`. That is all debt of this address. If the collateral
and the insurance fund can't pay it, this line runs:

```solidity
borrowVars.borrowPool.repayBorrowEndByOpenLev(borrower, liquidateVars.repayAmount);   // ⚠️ erase the rest
```
([contracts_OPBorrowing.sol:311-322](sources/OPBorrowing_d3150b/contracts_OPBorrowing.sol#L311-L322))

---

## Root cause — why it was possible

**Two products share one debt number, and the only check that separates them can be passed in the middle of a trade.**

- The pool can't tell a margin debt from a loan debt.
- `liquidate` therefore erases a debt that never belonged to the loan position.
- The check looks at `trade.held`, which is written after the call to the user's contract. It should look at the debt
  itself, which exists already.

### What is not the cause

- **Price manipulation.** The attacker's swap changed the BUSDT price only a little. The position could be liquidated
  because it had 1,000,000 wei of collateral and "33 WBNB of debt", not because of the price.
- **Self-liquidation.** The attacker liquidated their own position. A second account could do the same with the same
  result.
- **The failed `buy` call.** The trace shows `sell amount not enough` ([output.txt:609](output.txt)). This is correct
  behavior: the collateral can't pay the debt. The mistake is which debt was used.

---

## Preconditions

- Both products are active for the same market and pool.
- The margin trade accepts a swap through a contract that the user chooses (the 1inch path).
- The attacker has at least the required amount of xOLE. A lock of 1 wei was enough ([output.txt:554-556](output.txt)).
- About 5 BNB for the deposit of the margin trade.

---

## Step-by-step attack walkthrough

| # | Step | Amount | Trace |
|---|---|---:|---|
| 1 | Lock 1 wei of OLE/USDC liquidity to get xOLE | 1 wei | [output.txt:172](output.txt) |
| 2 | Buy BUSDT for the deposit | 5 BNB → 2,961.15 BUSDT | [output.txt:247](output.txt) |
| 3 | `marginTrade(24, …)` with the attacker's executor | | [output.txt:271](output.txt) |
| 4 | The pool lends to the attacker's margin trade | 33.127666 WBNB | [output.txt:336-360](output.txt) |
| 5 | 1inch calls the attacker's executor, which sells the WBNB | 19,530.91 BUSDT | [output.txt:391-416](output.txt) |
| 6 | Still in the executor: `OPBorrowing.borrow` with tiny collateral | 1,000,000 wei BUSDT | [output.txt:443](output.txt) |
| 7 | The check reads `trade.held` = 0 and passes | | [output.txt:445-452](output.txt) |
| 8 | The margin trade is recorded | 22,492.68 BUSDT | [output.txt:522-528](output.txt) |
| 9 | `liquidate`: the user's debt is read from the pool | 33.127666 WBNB | [output.txt:540-542](output.txt) |
| 10 | The collateral is sold | 1,694 wei WBNB | [output.txt:638](output.txt) |
| 11 | The insurance fund pays; the rest is erased | 0.014813 WBNB paid, **33.112853 WBNB erased** | [output.txt:658-674](output.txt) |
| 12 | Three blocks later: `payoffTrade` | 22,492.06 BUSDT received, 0 WBNB paid | see below |

---

## Profit / loss accounting

| | Amount |
|---|---:|
| WBNB lent by the pool | 33.127666 |
| WBNB that came back | 0.014813 |
| **WBNB lost by the pool and its lenders** | **33.112853** |
| Attacker's deposit | 5 BNB (2,961.15 BUSDT) |
| **Attacker's payout** | **22,492.06 BUSDT** |

The $234K in the PoC header is more than this one market. We didn't check the rest.

---

## Diagrams

### Sequence of the attack (TX1)

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant M as OpenLevV1 (margin)
    participant P as Lending pool
    participant X as Attacker's executor
    participant L as OPBorrowing (loans)

    A->>M: marginTrade, deposit 2,961 BUSDT
    M->>P: borrow 33.13 WBNB for the attacker
    M->>X: swap WBNB to BUSDT
    rect rgb(255,235,238)
    X->>L: open a loan position, 1,000,000 wei
    L->>M: does this user have a margin trade?
    M-->>L: no, not recorded yet
    end
    X-->>M: BUSDT
    M->>M: record the trade: 22,492 BUSDT
    A->>L: liquidate my position
    L->>P: what does this user owe?
    P-->>L: 33.13 WBNB
    L->>P: pay 0.0148 WBNB, erase the rest
```

### One debt number for two products

```mermaid
flowchart TD
    T["Margin trade<br/>22,492 BUSDT"] --> D["Pool: this user owes 33.13 WBNB"]
    S["Loan position<br/>1,000,000 wei of collateral"] --> D
    D --> Q["The loan is liquidated<br/>the pool erases 33.11 WBNB"]
    Q --> R["Margin trade: 22,492 BUSDT<br/>debt 0"]

    style D fill:#fff3e0,stroke:#ef6c00
    style Q fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style R fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Live-trace — what actually happened on the fork

The original test fails with `HI0` at the last step ([output.txt:730-740](output.txt)). This is a problem of the test,
not of the attack. The test moves to the second transaction with `vm.rollFork`, which loads the real chain state and
drops the changes from the first transaction. So the margin trade is gone when `payoffTrade` runs.

Everything up to the erased debt is in the trace. For the last step we wrote a test that uses `vm.roll` and keeps the
state: `test_vulnerable_marginDebtWrittenOff` in [test/OpenLeverage2_patch.sol](test/OpenLeverage2_patch.sol). It pays
out 22,492.06 BUSDT and takes no WBNB.

---

## Remediation

1. **Check the debt, not the trade record.** Don't open a loan position for a user who already owes the pool.
2. **Give each product its own debt.** For example, use a separate account in the pool for each position.
3. **Use one reentrancy lock for both contracts.** They share state, so they must share the lock.
4. **Record the trade before you call another contract.** And don't let the user choose which contract is called in the
   middle of it.
5. **When you erase a debt, check where it came from.** A position that never borrowed anything should have nothing to
   erase.

---

## Fix

**Refuse to open a borrowing position for an address that already owes the pool.** `OPBorrowing.borrow()`
now reverts with `BMB` when the borrower has no collateral in the market but already has debt in the
market's borrow pool. One line changes, on what was a blank line, so every other line number stays the
same. No storage layout change, no interface change.

```diff
         controller.collBorrowAllowed(marketId, borrower, collateralIndex);
 
         BorrowVars memory borrowVars = toBorrowVars(marketId, collateralIndex);
-
+        require(activeCollaterals[borrower][marketId][collateralIndex] > 0 || OPBorrowingLib.borrowStored(borrowVars.borrowPool, borrower) == 0, "BMB");
         MarketConf storage marketConf = marketsConf[marketId];
         collateral = OPBorrowingLib.transferIn(borrower, IERC20(borrowVars.collateralToken), wETH, collateral);
```

**Why it stops the exploit.** `OpenLevV1` (margin trading) and `OPBorrowing` borrow from the same
LPool, and the pool keeps one debt balance per address. `OPBorrowing.liquidate()` treats the
borrower's whole pool debt (`borrowCurrent`) as its own position's debt, and when the collateral
cannot cover it, `repayBorrowEndByOpenLev()` closes the account's debt. The controller is meant to
keep the two products apart: `collBorrowAllowed()` rejects a borrower whose `activeTrades[...].held`
is non-zero. But `marginTrade()` borrows first (`borrowBehalf`, line 125 of `OpenLevV1.sol`) and
writes `trade.held` only after the swap (line 162), and the 1inch swap calls an attacker-chosen
executor. From that callback the attacker opened an `OPBorrowing` position with 1,000,000 wei of
BUSDT collateral, sitting on top of the 33.13 WBNB margin-trade debt. Self-liquidating it repaid
0.0148 WBNB (essentially the market's insurance fund) and wrote the rest of the 33.13 WBNB off. In a later block
`payoffTrade()` repaid the now-zero debt and paid out the whole position. With the fix, the callback's
`borrow()` sees 33.13 WBNB of pool debt and no collateral and reverts with `BMB`; the executor's
`require` turns that into `Call to borrow not successful` and the whole first transaction reverts.
No position is opened, nothing is liquidated or written off, and the pool keeps its 154.00 WBNB of
cash.

**Provenance.** No post-mortem or fix commit was found: the DeFiHackLabs entry lists the analysis
as pending, and OpenLeverage's GitHub repositories have no fix commit. About two weeks after the
attack OpenLeverage upgraded both proxies (`OPBorrowing` implementation
`0x5CeB6D3d151a9dcbbae42b930aE6018d53B2484d`, block 37,965,680, and `OpenLevV1` implementation
`0xd39A7F7434f5674871f37919c4B98803Ed160aBa`, block 37,965,570; both verified on
[Sourcify](https://sourcify.dev/server/v2/contract/56/0x5CeB6D3d151a9dcbbae42b930aE6018d53B2484d)).
The new code replaces `OPBorrowing.borrow()` / `addMarket()` and `OpenLevV1.marginTrade()` /
`marginTradeFor()` / `payoffTrade()` with `revert("Paused")`, which retires the products rather
than fixing them. This patch is ours. It enforces the invariant that the controller's `BMB` check
was meant to hold (an `OPBorrowing` position never shares pool debt with a margin trade) at the
point where the re-entrant call got past that check. The root cause is the shared per-address
pool debt, not price manipulation or self-liquidation: the
attacker's swap in the callback moved the BUSDT/WBNB price only slightly, and the position was
liquidatable because its "debt" was the margin trade's 33.13 WBNB. Remediation item 3 (a reentrancy
lock across `OpenLevV1` and `OPBorrowing`) would also block this path; forbidding
self-liquidation would not, since any other account could liquidate the position with the same
write-off.

**Verified with Foundry.** The patched source ([patch/src/contracts/OPBorrowing.sol](patch/src/contracts/OPBorrowing.sol))
is compiled with the on-chain contract's exact compiler settings, immutables carried over, and
etched over the `OPBorrowing` implementation at the fork block
([patch/runtime/](patch/runtime/0xd3150b1242315e16845fe21b536f53a82b6b85a5.hex)).
[test/OpenLeverage2_patch.sol](test/OpenLeverage2_patch.sol) runs the PoC's attack against both
versions. Its control test replays the second transaction with `vm.roll`, which keeps the first
transaction's state:

```bash
_shared/run_poc.sh 2024-04-OpenLeverage2_exp --match-path test/OpenLeverage2_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_marginDebtWrittenOff` (control, original code) | PASS: `marginTrade` borrows 33.127665 WBNB; after the self-liquidation the attacker's pool debt is 0 while the position (22,492.68 shares) stays open; 3 blocks later `payoffTrade` pays out 22,492.06 BUSDT and takes no WBNB |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts `Call to borrow not successful` (inner `BMB`); pool cash stays 154.004391 WBNB, total borrows unchanged, no position opened, attacker keeps only its 5 BNB seed |
| `test_patched_borrowerWithForeignDebtRejected` (the guard) | PASS: an address with margin debt in the WBNB pool gets `BMB` from `borrow()` |
| `test_patched_borrowAndRepayStillWork` (functionality) | PASS: a new borrower deposits 1,000 BUSDT and borrows 0.5 WBNB, borrows 0.1 more on the same position, repays 0.6 and gets the 1,500 BUSDT collateral back |

The functionality test restores `twaLiquidity[24]` to its on-chain value (8,135.77 WBNB /
4,962,110.07 BUSDT at block 37,470,328) because the offline state snapshot only holds the slots the
PoC itself reads.

**No in-browser replay.** This page has no EVM Playground, so there is no Patched mode to try here; the Foundry test above is what verifies the fix.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo does not compile as a whole under `forge test`):

```bash
_shared/run_poc.sh 2024-04-OpenLeverage2_exp -vvvvv
```

- **RPC:** a **BSC archive** endpoint is required (fork block 37,470,328 is long pruned by public nodes). `foundry.toml` uses `https://bsc-mainnet.public.blastapi.io`, which serves historical state at this block. (`https://bnb.api.onfinality.io/public` rate-limits with HTTP 429 during the heavy fork and was swapped out.)
- **Result:** the test **reverts with `HI0`** in TX2 (`payoffTrade`), as analyzed above. TX1 — the actual vulnerable path (`marginTrade` + the bad-debt `liquidate`) — executes successfully on the fork. To observe TX1 in isolation, the second-TX block-roll/`payoffTrade` would need to be replayed against the *real* attacker contract's persistent state, which a single Foundry test cannot reconstruct via `vm.rollFork`.

Expected tail:

```
[FAIL: HI0] testExploit() (gas: 2401266)
...
Encountered a total of 1 failing tests, 0 tests succeeded
```

---

*References: PoC header (Total Lost ~234K); BlockSec explorer txs `0xf78a85eb…6d02d5` and `0x21007110…186067`. Verified sources fetched via Etherscan V2 into [sources/](sources/).*
