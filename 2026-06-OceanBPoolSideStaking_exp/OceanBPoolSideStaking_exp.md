# Ocean Protocol BPool Exploit — Public `gulp()` Hands Uncollected Fees to Whoever Holds the Pool Shares

> **Vulnerability classes:** vuln/logic/incorrect-accounting · vuln/logic/missing-check
> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at [this project folder](.). Full verbose trace: [output.txt](output.txt). The vulnerable BPool and the SideStaking contract are verified on PolygonScan and fetched into [sources/](sources) (`BPool_BB3051/`, `SideStaking_3EFDD8/`).

---
## Key info
| | |
|---|---|
| **Loss** | ~127,861 mOCEAN (Ocean's token on Polygon; the attacker ends with 127,861.011180850512933264 mOCEAN from a 0 start balance) [output.txt:1565](output.txt) |
| **Vulnerable contract** | Ocean `BPool` implementation — [`0xBB3051dF2D3E408DAE6E6dAa2296BC6215F0dCFd`](https://polygonscan.com/address/0xBB3051dF2D3E408DAE6E6dAa2296BC6215F0dCFd#code) (paired with `SideStaking` — [`0x3EFDD8f728c8e774aB81D14d0B2F07a8238960f4`](https://polygonscan.com/address/0x3EFDD8f728c8e774aB81D14d0B2F07a8238960f4#code)) |
| **Attacker EOA** | [`0x3Fa8cF7FeA68C8E76A9838d77889464DdFb6a6cf`](https://polygonscan.com/address/0x3Fa8cF7FeA68C8E76A9838d77889464DdFb6a6cf) |
| **Attack contract** | [`0xDd4BFD70117b5B6B343fC8D2c8C0075d095dBEE5`](https://polygonscan.com/address/0xDd4BFD70117b5B6B343fC8D2c8C0075d095dBEE5) |
| **Attack tx** | [`0x6dc8a7fba1303faef3ec7afa770b90b17ec5ecd73b51229277a9b0492e285796`](https://polygonscan.com/tx/0x6dc8a7fba1303faef3ec7afa770b90b17ec5ecd73b51229277a9b0492e285796) |
| **Chain / block / date** | Polygon / 89,107,756 / 2026-06 |
| **Compiler** | Solidity (verified on PolygonScan; BPool uses a Balancer `BPool`/`BMath` fork, SideStaking uses OZ `SafeMath` + `ReentrancyGuard`) |
| **Bug class** | `gulp()` adds every token above the pool's recorded balance to the shareholders' liquidity, including fees that belong to someone else |

## TL;DR

Ocean's pools held far more mOCEAN than they had on record, because collected fees stay in the pool until someone withdraws them. A public function, `gulp()`, added all of that extra money to the pool's shared liquidity. The attacker bought almost all the shares of a pool, called `gulp()`, and cashed the shares out, taking the fees. Across 8 pools this earned 127,861 mOCEAN.

Pool 1 shows how it works. Before the attack it held **3,001.13 mOCEAN** but had only **74.53** on record.

1. The attacker borrows 1,261.59 mOCEAN in a flash swap.
2. They deposit all of it into pool 1. The price of a share depends on the recorded 74.53, so this buys most of the
   shares. The record rises to 1,336.12, which is correct: 74.53 + 1,261.59.
3. They call [`gulp(mOCEAN)`](sources/BPool_BB3051/contracts_pools_balancer_BPool.sol#L1241-L1249). It sets the record
   to the pool's real balance: 1,336.12 → **4,262.73** ([output.txt:2320](output.txt)). The 2,926.60 mOCEAN of
   uncollected fees now belongs to the shareholders, which is mostly the attacker.
4. They redeem their shares for **4,024.94 mOCEAN** and use it to do the same in the next pool.

After 8 pools they repay the flash swap and keep the rest.

## Background — what Ocean Protocol BPool/SideStaking does

Ocean Protocol's data-token economy wraps Balancer's `BPool` to create automated market for "datatokens" against a base token (here `mOCEAN`). Each market is an Ocean `BPool` proxy delegating to the `BPool` implementation at `0xBB3051…`. The implementation:

- Binds two tokens: `_baseTokenAddress` (mOCEAN) and `_datatokenAddress` (`0x50C7448E…`, the OCEAN datatoken for these pools), each at a fixed 50/50 weight (`SideStaking._notifyFinalize` sets `baseTokenWeight = datatokenWeight = 5 * BASE`).
- Exposes single-sided helpers around the base token only: `joinswapExternAmountIn(tokenAmountIn, minPoolAmountOut)` adds base-token liquidity, and `exitswapPoolAmountIn(poolAmountIn, minAmountOut)` removes it. Unlike canonical Balancer, these are not generic per-token swaps — they hardcode `_baseTokenAddress`.
- Wires a `SideStaking` controller. On every base-token join, the pool computes a matching datatoken amount `ssAmountIn = calcSingleInGivenPoolOut(datatokenRecord.balance, totalSupply, poolAmountOut)` and, if `ssContract.canStake(...)`, calls `ssContract.Stake(datatoken, ssAmountIn)` which just increases SideStaking's allowance, then the pool `_pullUnderlying(datatoken, _controller, ssAmountIn)` and mints the same `poolAmountOut` BPT to `_controller`. The symmetric `UnStake` is invoked on exit.
- Keeps two numbers for each token. `_records[token].balance` is the liquidity that belongs to the shareholders, and all prices use it. `IERC20(token).balanceOf(this)` is what the contract really holds.
- Collects two fees on each trade, one for the Ocean community (OPC) and one for the marketplace. They stay in the pool contract, counted in `communityFees` and `publishMarketFees`, until `collectOPC()` or `collectMarketFee()` sends them out. They are **not** part of `_records`, so the real balance is normally higher than the record.

SideStaking adds datatokens whenever a user adds base tokens, so that both sides of the pool grow together. It runs
during the attack, but it plays no part in the bug.

## The vulnerable code

All snippets are from the verified source,
[contracts_pools_balancer_BPool.sol](sources/BPool_BB3051/contracts_pools_balancer_BPool.sol).

### 1. `gulp()` books everything as liquidity (the bug)

```solidity
// Absorb any tokens that have been sent to this contract into the pool
function gulp(address token)
    external
    _lock_
{
    require(_records[token].bound, "ERR_NOT_BOUND");
    uint256 oldBalance = _records[token].balance;
    _records[token].balance = IERC20(token).balanceOf(address(this));   // ⚠️ includes uncollected fees
    emit Gulped(token,oldBalance, _records[token].balance);
}
```
([BPool.sol:1241-1249](sources/BPool_BB3051/contracts_pools_balancer_BPool.sol#L1241-L1249))

`gulp()` comes from Balancer V1, which Ocean copied. In Balancer, every token in the pool belongs to the shareholders,
so the function is safe. Ocean changed that when it added fees that wait inside the pool. It kept `gulp()` as it was.

### 2. Fees stay in the pool but outside the record

On each swap, the pool keeps the fees and adds them to separate counters
([BPool.sol:791-798](sources/BPool_BB3051/contracts_pools_balancer_BPool.sol#L791-L798)):

```solidity
communityFees[tokenInOutMarket[0]] = badd(communityFees[tokenInOutMarket[0]],_swapfees.oceanFeeAmount);
publishMarketFees[tokenInOutMarket[0]] =
badd(publishMarketFees[tokenInOutMarket[0]],_swapfees.publishMarketFeeAmount);
// ...
inRecord.balance = badd(inRecord.balance, balanceInToAdd);
```

This part is right. The record must not include money owed to others. `gulp()` breaks that rule. It also leaves the two
counters unchanged, so the pool still promises to pay fees that are now gone.

### 3. Shares are priced from the record

```solidity
poolAmountOut = calcPoolOutGivenSingleIn(
    inRecord.balance,          // the record, not the real balance
    _totalSupply,
    tokenAmountIn
);
require(poolAmountOut >= minPoolAmountOut, "ERR_LIMIT_OUT");
inRecord.balance = badd(inRecord.balance, tokenAmountIn);
```
([BPool.sol:983-991](sources/BPool_BB3051/contracts_pools_balancer_BPool.sol#L983-L991), in `joinswapExternAmountIn`)

Joining is correct too: the record grows by exactly the amount deposited. But with 74.53 mOCEAN on record, a deposit of
1,261.59 buys nearly the whole pool, although the contract really holds 3,001.13. `exitswapPoolAmountIn` uses the record
the same way when it pays out.

## Root cause — why it was possible

**`gulp()` treats all tokens in the contract as the shareholders' money, and anyone can call it at any time.** The
caller can become the main shareholder first, in the same transaction.

The attack needs the two steps in this order:

| Pool 1 | Record | Real balance |
|---|---:|---:|
| Before the attack ([output.txt:1652](output.txt)) | 74.53 | 3,001.13 |
| After the attacker's deposits | 1,336.12 | 4,262.73 |
| **After `gulp()`** ([output.txt:2320](output.txt)) | **4,262.73** | 4,262.73 |

The gap is 2,926.60 mOCEAN before and after the deposits. It is exactly the community fee that pool 1 still owed:
`getCurrentOPCFees()` returned 2,926.602690439396756443 mOCEAN one block before the attack, equal to the jump in the
`Gulped` event down to the last digit. The marketplace fee was 0.

 So the deposits don't create it. They decide who gets it:
if someone had called `gulp()` earlier, the money would have gone to the shareholders of that moment.

Two things that look suspicious are not the cause:

- **Joining and leaving with a single token.** Without `gulp()`, depositing 1,261.59 and withdrawing again returns
  1,261.59, less a few wei.
- **SideStaking's matching deposits.** They add datatokens and update the datatoken record correctly. They never touch
  mOCEAN.

## Preconditions

- **Permissionless.** `joinswapExternAmountIn`, `gulp`, and `exitswapPoolAmountIn` are all `external` with no access control. Any EOA/contract can call them.
- **Flash loan needed for capital.** The attacker needs a working base-token balance to drive the joins; a same-token UniswapV2 flash swap (`uniswapV2Call`) supplies ~1,261.59 mOCEAN at 0.3% fee. No privileged role, no governance, no off-chain component.
- **The pool holds more mOCEAN than its record shows.** All 8 pools did: they held 180,364.71 mOCEAN in total.
- **Pool must be finalized and bound to the base token** (`_finalized == true`, `_records[base].bound == true`) — the normal operating state of every live Ocean market pool.
- **SideStaking vesting headroom** must be non-zero so `canStake` returns true — also normal for live pools with ongoing vesting.

## Attack walkthrough (with on-chain numbers from the trace)

The PoC forks Polygon at block 89,107,756 and reproduces the on-chain sequence across the 8 victim pools. All figures are raw mOCEAN (18 decimals) from [output.txt](output.txt).

| Step | Action | Number (mOCEAN) | Source |
|------|--------|-----------------|--------|
| 0 | Attacker starting balance | 0.000000000000000000 | [output.txt:1564](output.txt) |
| 1 | Flash-borrow from UniswapV2 pair `0xEC55…` via `flashPair.swap(1261592155170953963849, 0, …)` | +1,261.592155170953963849 | [output.txt:1625](output.txt), [output.txt:1628](output.txt) |
| 2 | **Pool 1 (`0xe783…0DA5`)** — 8 iterative single-sided joins, each capped at `getBalance(mOCEAN)/2 - 1` | joins of 37.27, 55.90, 83.85, 125.77, 188.66, 282.98, 424.48, 62.69 | [output.txt:1658–2240](output.txt) |
| 3 | `gulp(mOCEAN)` on pool 1 — internal record 1,336.12 → real balance **4,262.73** (+2,926.60, the uncollected community fee) | record resync | [output.txt:2320](output.txt) |
| 4 | 5 single-sided exits from pool 1, burning the minted BPT | base token out 2,131.36 + 1,065.68 + 532.84 + 266.42 + 28.64 ≈ **4,024.94** | [output.txt:2339](output.txt), [output.txt:2399](output.txt), [output.txt:2459](output.txt), [output.txt:2519](output.txt), [output.txt:2579](output.txt) |
| 5 | Repeat steps 2–4 for pools 2–8 (each with its own `gulp` resync, e.g. pool 2 gulp 4,150.62 → 6,203.77; pool 8 gulp 126,861.98 → 157,695.82) | cumulative drain | [output.txt:3397](output.txt), [output.txt:4534](output.txt), [output.txt:5754](output.txt), [output.txt:6974](output.txt), [output.txt:8111](output.txt), [output.txt:8856](output.txt), [output.txt:9481](output.txt) |
| 6 | Repay UniswapV2 flash: `borrowed * 1000/997 + 1` = 1,265.388320131348007873 | −1,265.388320131348007873 | [output.txt:9670](output.txt) |
| 7 | Forward remaining profit to attacker EOA | transfer of 127,861.011180850512933264 | [output.txt:9714](output.txt) |
| 8 | Attacker ending balance | **127,861.011180850512933264** | [output.txt:1565](output.txt), [output.txt:9722](output.txt) |

**Profit/loss accounting:** Borrowed 1,261.592 mOCEAN; repaid 1,265.388 mOCEAN (flash fee ≈ 3.797 mOCEAN, 0.3%); net profit to attacker ≈ **127,861.011 mOCEAN**, taken from the unrecorded balances of the 8 pools. The `assertGt(127861.011…, 120000, "mOCEAN profit")` passes [output.txt:9738](output.txt). The `[PASS]` line is at [output.txt:1562](output.txt).

The attacker reuses the money. The 4,024.94 mOCEAN from pool 1 is the deposit for pool 2, and so on, so each pool can be
bought out more completely than the last.

## Diagrams

### Attack sequence (single pool)

```mermaid
sequenceDiagram
    participant ATK as Attacker contract
    participant FL as UniswapV2 pair (mOCEAN flash)
    participant POOL as Ocean BPool (mOCEAN base)
    participant SS as SideStaking controller
    ATK->>FL: swap(borrow 1261.59 mOCEAN)
    FL->>ATK: transfer 1261.59 mOCEAN, call uniswapV2Call
    loop repeated joins, capped at getBalance/2 - 1
        ATK->>POOL: joinswapExternAmountIn(tokenAmountIn)
        POOL->>POOL: _records[base] += tokenAmountIn only
        POOL->>SS: canStake and Stake(datatoken, ssAmountIn)
        SS-->>POOL: approve datatoken pull
        POOL->>POOL: pull datatoken, mint BPT to ATK and SS
        Note over POOL: record grows by exactly the deposit<br/>old unrecorded fees are still outside it
    end
    ATK->>POOL: gulp(mOCEAN)
    Note over POOL: record := real balance<br/>1,336.12 -> 4,262.73 in pool 1
    loop exits burning BPT
        ATK->>POOL: exitswapPoolAmountIn(poolAmountIn)
        POOL->>POOL: payout is based on the higher record
        POOL-->>ATK: transfer mOCEAN greater than deposited
        POOL->>SS: UnStake(datatoken)
    end
    ATK->>FL: repay 1265.39 mOCEAN (0.3 percent fee)
    ATK->>ATK: keep 127861.01 mOCEAN profit
```

### Why the flaw yields profit

```mermaid
flowchart TD
    A["Pool 1 really holds 3,001.13 mOCEAN<br/>record: 74.53"] --> B["Attacker deposits 1,261.59<br/>shares are priced from the record,<br/>so they get most of them"]
    B --> C["record: 1,336.12<br/>real balance: 4,262.73"]
    C --> D["gulp()<br/>record := 4,262.73"]
    D --> E["2,926.60 mOCEAN of fees now belongs<br/>to the shareholders"]
    E --> F["Attacker redeems their shares<br/>for 4,024.94 mOCEAN"]

    style D fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style E fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

## Remediation

1. **Don't let `gulp()` raise the record.** It may lower it when tokens have really left the pool. This is the fix below.
2. **If `gulp()` must add stray tokens, subtract what is owed first.** The record should never include `communityFees` or
   `publishMarketFees`. This alone may not be enough: any other extra balance would still go to whoever buys the shares
   just before the call.
3. **Keep other people's money out of the pool.** Sending fees to a separate contract on each trade removes the gap.
4. **Review copied code when you change its assumptions.** `gulp()` was safe in Balancer because the pool held only
   shareholders' tokens. Ocean's fee design ended that.
5. **Test that one transaction can't profit.** Join, call every public function, exit, and check that the caller never
   ends with more than they started with.

## Fix

**Let `gulp()` only lower a reserve record, never credit surplus tokens to LPs.** `gulp()` now
sets `_records[token].balance` to the pool's real balance only when that balance is lower
(tokens really left the pool); it no longer raises the record to `balanceOf(pool)`. Nothing else
changes: no storage layout change, no interface change, the join/exit math is untouched.

```diff
-    // Absorb any tokens that have been sent to this contract into the pool
+    // Sync a record down to the real balance (tokens lost from the pool). Tokens held
+    // above the record (OPC and market fees, stray transfers) are not LP liquidity:
+    // never credit them to whoever holds BPT at the moment of the call
     function gulp(address token)
         external
         _lock_
     {
         require(_records[token].bound, "ERR_NOT_BOUND");
         uint256 oldBalance = _records[token].balance;
-        _records[token].balance = IERC20(token).balanceOf(address(this));
+        uint256 realBalance = IERC20(token).balanceOf(address(this));
+        if (realBalance < oldBalance) _records[token].balance = realBalance;
         emit Gulped(token,oldBalance, _records[token].balance);
     }
```

**Why it stops the exploit.** The profit does not come from the joins: each pool already held far
more mOCEAN than its record before the attack (pool 1: 3,001.13 real against a 74.53 record;
180,364.71 mOCEAN across the 8 pools, most of it unrecorded). Ocean's BPool keeps the OPC and
publish-market fees in the pool outside `_records` by design, so the real balance normally exceeds
the record. The attacker first mints most of the BPT at the low record with single-sided joins
(pool 1's record goes 74.53 → 1,336.12, booked correctly), then calls `gulp()`, which raised the
record to the real 4,262.73 and turned the ~2,926.6 mOCEAN surplus into LP liquidity that the exits
redeemed (4,024.94 out for 1,261.59 in). With the fix `gulp()` leaves the record at 1,336.12, the
exits pay back only the 1,261.59 deposited, and after all 8 pools the contract cannot repay the
1,265.39 mOCEAN flash loan: the transaction reverts with `ERC20: transfer amount exceeds balance`
and the pools keep all their mOCEAN.

**Provenance.** No Ocean Protocol post-mortem or patched `BPool` was found (the V4 pools had been
deprecated, and `oceanprotocol/contracts` still ships the same `gulp()`); public coverage only
names single-sided join/exit accounting. The fix is derived from the trace and is Remediation item
1 above. The joins and the SideStaking mirror do
not create the record/balance gap: the joins move the mOCEAN record by exactly the amount deposited,
and the gap that `gulp()` absorbs (e.g. 1,336.12 → 4,262.73 in pool 1) equals the surplus the pool
already held before the attack.

**Verified with Foundry.** The patched source
([patch/src/contracts/pools/balancer/BPool.sol](patch/src/contracts/pools/balancer/BPool.sol)) is
compiled with the on-chain implementation's exact compiler settings (the bytecode match is exact) and
etched over the `BPool` implementation at the fork block
([patch/runtime/](patch/runtime/0xbb3051df2d3e408dae6e6daa2296bc6215f0dcfd.hex)); the 8 pools are
EIP-1167 clones of it. Tests: [test/OceanBPoolSideStaking_patch.sol](test/OceanBPoolSideStaking_patch.sol).

```bash
_shared/run_poc.sh 2026-06-OceanBPoolSideStaking_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPools` (control, original code) | PASS: attacker profit 127,861.01 mOCEAN; the 8 pools lose 127,864.81 |
| `test_vulnerable_gulpSurplusCaptured` (control, own 1,261.59 mOCEAN, no flash loan) | PASS: 4,024.94 after pool 1, 129,126.40 after all 8 pools |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `ERC20: transfer amount exceeds balance`; the pools keep 180,364.71 mOCEAN |
| `test_patched_gulpSurplusNotCapturable` (same cycles, own funds) | PASS: 1,261.59 mOCEAN back after all 8 pools (7,792 wei less than deposited) |
| `test_patched_joinExitAndGulpStillWork` (functionality) | PASS: an LP joins 10 mOCEAN and exits with 10 (+17 wei rounding); `gulp()` leaves the record alone while the pool holds a surplus and syncs it down when the real balance drops below it |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" lands on pool 1's `gulp()`, where the record now
stays at 1,336.12 mOCEAN instead of jumping to 4,262.73.

## How to reproduce

The PoC runs **fully offline** via the shared anvil harness from the committed [anvil_state.json](anvil_state.json) — no RPC needed. From the registry root:

```bash
_shared/run_poc.sh 2026-06-OceanBPoolSideStaking_exp -vvvvv
```

- **Fork:** Polygon, block `89,107,756` (set via `FORK_BLOCK` constant in the PoC, `vm.createSelectFork("http://127.0.0.1:8549", FORK_BLOCK)`).
- **Expected tail:** `[PASS] testExploit()` followed by
  ```
  Attacker Before exploit mOCEAN Balance: 0.000000000000000000
  Attacker After exploit mOCEAN Balance: 127861.011180850512933264
  ```
  (full verbose trace in [output.txt](output.txt); the local run reproduces the on-chain profit to the wei). The `assertGt(profit, 120_000 ether)` confirms the drain exceeds the 120K mOCEAN floor. If the local run reverts, the exploit still holds on-chain per the [PolygonScan transaction trace](https://polygonscan.com/tx/0x6dc8a7fba1303faef3ec7afa770b90b17ec5ecd73b51229277a9b0492e285796).

*Reference: [defimonalerts (X/Twitter)](https://x.com/defimonalerts/status/2070362661540286735).*
