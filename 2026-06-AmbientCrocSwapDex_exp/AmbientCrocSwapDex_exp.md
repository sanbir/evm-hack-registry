# Ambient (CrocSwap) Exploit — A Skipped Update Pays $33,000 in Fees to a Position Worth Less Than a Cent

> **Vulnerability classes:** vuln/logic/missing-state-update · vuln/logic/fee-calculation · vuln/arithmetic/underflow

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). The fork is served offline from the bundled
> `anvil_state.json` (a local anvil instance), so no public archive RPC is needed.
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source (active CrocSwapDex implementation + WarmPath module at the fork block):
> [contracts_mixins_SettleLayer.sol](sources/CrocSwapDex_AaAaAA/contracts_mixins_SettleLayer.sol),
> [contracts_callpaths_WarmPath.sol](sources/WarmPath_d26876/contracts_callpaths_WarmPath.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **~33.72 WETH + ~55,913.81 USDC** extracted from Ambient's ETH/USDC pool in a single tx (`33.722565733260544689` WETH and `55,913.808223` USDC asserted by the PoC; together ≈ the ~$67.85K the attack helper netted after converting USDC→WETH on-chain) |
| **Vulnerable contract** | `LevelBook.crossLevel()`, compiled into Ambient's swap contract `HotProxy` [`0xa9dd587ad17aed82cac5596b16dcc9defec885cb`](https://etherscan.io/address/0xa9dd587ad17aed82cac5596b16dcc9defec885cb). Users call it through `CrocSwapDex` [`0xAaAaAAAaA24eEeb8d57D431224f73832bC34f688`](https://etherscan.io/address/0xAaAaAAAaA24eEeb8d57D431224f73832bC34f688#code) |
| **Victim pool** | Ambient native-ETH / USDC pool, `poolIdx = 420` inside CrocSwapDex (single-contract AMM; no separate pair address) |
| **Flash source** | Balancer Vault — [`0xBA12222222228d8Ba445958a75a0704d566BF2C8`](https://etherscan.io/address/0xBA12222222228d8Ba445958a75a0704d566BF2C8) (1 wei USDC + 50 WETH, **0 fee**) |
| **Attacker EOA** | [`0x0000000000037E625B2502C26029Aea237f102aF`](https://etherscan.io/address/0x0000000000037E625B2502C26029Aea237f102aF) |
| **Attacker contract** | `0xAAC14D196A9E27923A92D8e87E3b6A5DCD4fEc1B` |
| **Attack tx** | [`0xb2fc668c42623261074de6fc30d583efede2b0e20d7aded42b7b634f9322ff52`](https://etherscan.io/tx/0xb2fc668c42623261074de6fc30d583efede2b0e20d7aded42b7b634f9322ff52) |
| **Chain / block / date** | Ethereum mainnet / fork block 25,266,404 / June 2026 |
| **Compiler** | Solidity v0.8.19+commit.7dd6d404, optimizer **enabled**, **1,000,000 runs** (from `sources/.../_meta.json`) |
| **Bug class** | A gas optimization skips an update that is needed, and the fee counter wraps around |

---

## TL;DR

Ambient counts trading fees for each price range. When the price enters a range, a counter at its border must be updated. To save gas, the code skipped this update when two numbers were equal. But exactly in this case the update is necessary. The attacker created a tiny position, moved the price into it, and Ambient believed that it had earned an enormous amount of fees. A position that cost 0.0007 USDC paid out **33,016.99 USDC** and also about 57.55 ETH.

1. The attacker borrows 50 WETH and moves the price of the ETH/USDC pool up with 13 swaps
   ([output.txt:122-590](output.txt)).
2. They create a very small position just above the new price. It costs **736 wei of USDC**
   ([output.txt:592-611](output.txt)).
3. One more small swap moves the price into this position. The update of the counter is skipped
   ([output.txt:616-632](output.txt)).
4. They collect the "fees" of the position: **33,016.99 USDC** ([output.txt:635](output.txt)) and ETH, which Ambient adds to
   their account.
5. They swap back, withdraw **83.72 ETH** ([output.txt:760-767](output.txt)) and repay the 50 WETH. They keep **33.72 WETH
   and 55,913.81 USDC** ([output.txt:789-806](output.txt)).

---

## Background — what Ambient (CrocSwap) does

Ambient is an exchange with concentrated liquidity, like Uniswap V3. A liquidity provider chooses a price range and earns fees
only while the price is inside it. Prices are divided into small steps, called **ticks**.

**How are the fees counted?** The pool can't update every position after each trade. It uses two kinds of counters:

- `feeGlobal`: all fees that the pool has earned so far.
- `feeOdometer_`: one counter for each border tick. It stores the fees that were earned on the **other side** of this tick.

When the price crosses a tick, "this side" and "the other side" change places. So the counter must be updated:

```
new counter = feeGlobal − old counter
```

The fees inside a range are the difference between its upper and lower border.

**Your account in Ambient.** You can keep ETH inside Ambient and pay for swaps from this balance ("surplus collateral"). The
attacker used it, but it isn't the bug.

---

## The vulnerable code

### 1. The update is skipped

```solidity
function crossLevel (bytes32 poolIdx, int24 tick, bool isBuy, uint64 feeGlobal)
    internal returns (int128 liqDelta, bool knockoutFlag) {
    ...
    if (feeGlobal != lvl.feeOdometer_) {                      // ⚠️ skipped if both are equal
        lvl.feeOdometer_ = feeGlobal - lvl.feeOdometer_;
    }
```
([LevelBook.sol:57-68](sources/CrocSwapDex_AaAaAA/contracts_mixins_LevelBook.sol#L57-L68))

The author probably thought: if both numbers are equal, there is nothing to do. But then the new value must be **0**, not
`feeGlobal`.

### 2. The difference may wrap around

```solidity
uint64 feeLower = pivotFeeBelow(poolIdx, lowerTick, currentTick, feeGlobal);
uint64 feeUpper = pivotFeeBelow(poolIdx, upperTick, currentTick, feeGlobal);

unchecked {
    return feeUpper - feeLower;                               // negative → a huge number
}
```
([LevelBook.sol:235-247](sources/CrocSwapDex_AaAaAA/contracts_mixins_LevelBook.sol#L235-L247))

This `unchecked` is intended. In normal use, only the change between two moments is important, and the wrap-around cancels out.
With a wrong counter it doesn't.

---

## Root cause — why it was possible

**The skipped case is not rare. It happens always when a new border is crossed before new fees have been counted.**

A new border tick above the price starts with `feeOdometer_ = feeGlobal`. If the price crosses it at once, `feeGlobal` is still
the same, and the update is skipped. Let G be `feeGlobal`:

| | Lower border | Upper border | Fees in the range |
|---|---:|---:|---:|
| Position created, price below it | 0 | 0 | 0 |
| Price inside, correct code | 0 | 0 | **0** |
| Price inside, original code | **G** | 0 | **0 − G**, which wraps to 2⁶⁴ − G |

The position existed for only two swaps. The code believed that it had been earning since long before the pool existed.

CrocSwap repaired this line in its own code ("Correct gas optimization corner case"), but the deployed contract still had the
old version.

### What is not the cause

- **Paying with the ETH balance inside Ambient.** Ambient subtracts the ETH of each swap from the attacker's balance. This is a
  real payment. Our patch doesn't change this part, and the attack fails.
- **Moving the price.** The attacker paid for each step. With the correct counter, they end with less than they started: 49.51
  ETH instead of 50.
- **Withdrawing the full balance.** The function pays what the account shows. The number in the account was wrong before.

---

## Preconditions

- The old version of `crossLevel()`.
- A price level where the attacker can create a new border and cross it at once.
- Money to move the price: 50 WETH from a free flash loan.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Amount | Trace |
|---|---|---:|---|
| 1 | Flash loan from Balancer | 50 WETH | [output.txt:89-90](output.txt) |
| 2 | Deposit it into the account in Ambient | 50 ETH | [output.txt:115-120](output.txt) |
| 3 | 13 swaps: buy USDC with ETH from the account. Tick 202,381 → 212,781 | first swap: 8,696.84 USDC | [output.txt:122-615](output.txt) |
| 4 | Create a position from tick 212,784 to 212,816 | costs 0.000736 USDC | [output.txt:592-611](output.txt) |
| 5 | **Small swap: +19 ticks, the price enters the position** | 31.34 USDC | [output.txt:616-632](output.txt) |
| 6 | **Collect the fees of the position** | **33,016.99 USDC** and ETH | [output.txt:633-649](output.txt) |
| 7 | Swap USDC back to ETH | 18,728.22 USDC | [output.txt:650-759](output.txt) |
| 8 | Withdraw the account | 83.72 ETH | [output.txt:760-767](output.txt) |
| 9 | Repay Balancer | 50 WETH | [output.txt:773-786](output.txt) |

The ETH part of step 6 isn't in the trace, because Ambient only changes a number in the attacker's account. Our patch test
measured it: 57.55 ETH.

### Profit / loss accounting

| | WETH | USDC |
|---|---:|---:|
| Received by the attacker | **33.7226** | **55,913.81** |
| Trace | [output.txt:789-794](output.txt) | [output.txt:799-806](output.txt) |

This money belonged to the pool's liquidity providers.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant C as Ambient pool

    A->>C: 13 swaps, the price goes up
    A->>C: create a tiny position (0.0007 USDC)
    Note over C: new border: counter = feeGlobal
    A->>C: small swap, the price enters the position
    rect rgb(255,235,238)
    C->>C: counter = feeGlobal, so skip the update
    end
    A->>C: collect fees
    C->>C: 0 - feeGlobal = a huge number
    C-->>A: 33,016.99 USDC and about 57.55 ETH
    A->>C: swap back, withdraw everything
```

### The skipped update

```mermaid
flowchart TD
    X["The price crosses a new border<br/>counter = feeGlobal"] --> Q{"feeGlobal equal to counter?"}
    Q -->|"original code: skip"| B["counter stays feeGlobal"]
    Q -->|"fixed code: update"| G["counter = 0"]
    B --> BF["Fees in the range:<br/>0 - feeGlobal, wraps to a huge number"]
    G --> GF["Fees in the range: 0"]

    style B fill:#ffcdd2,stroke:#c62828
    style BF fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style G fill:#c8e6c9,stroke:#2e7d32
    style GF fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each magic number

- **13 steps of 800 ticks.** They raise the price by a factor of about 2.8 and change what the pool holds: more ETH, less USDC.
- **+3 ticks.** The new position starts just above the current price. So the next small swap crosses its lower border.
- **32 ticks wide, +19 ticks.** The price must stop inside the position: 212,781 + 19 = 212,800, between 212,784 and 212,816.
- **19,111,745,536 units of liquidity.** The fees are calculated from this number and the wrapped counter. A larger position would
  ask for more than the pool has.
- **50 WETH.** It pays for the swaps. The attacker gets most of it back when they swap in the other direction.

---

## Remediation

1. **Always update the counter.** The `if` saved a little gas and broke the calculation.
2. **Test gas optimizations against the simple version.** Run both with random inputs and compare the results. Equal numbers and
   zeros must be among the inputs.
3. **Limit the payout.** A position can't earn more fees than the pool has collected since the position was created.
4. **Be careful with `unchecked`.** Here it changed a small mistake into a huge number.
5. **Deploy your fixes.** The repair was in the repository, but not in the contract that held the money.

---

## Fix

**Always flip a tick's fee odometer when the price crosses it.** `LevelBook.crossLevel()` skipped the odometer flip whenever `feeGlobal == feeOdometer_`; the patch drops that guard so every crossing stores `feeGlobal - feeOdometer_`. Nothing else changes: same storage layout, same interface. This is the change CrocSwap committed to its own repository as [`1d4c2ef`](https://github.com/CrocSwap/CrocSwap-protocol/commit/1d4c2efc59ddc59613a481c1c728c013c0c674b0) ("Correct gas optimization corner case that causes LP positions to get stuck"). The HotProxy swap sidecar `0xa9dd…85cb` still ran the pre-fix code at the exploit block.

```diff
         liqDelta = isBuy ? crossDelta : -crossDelta;
 
-        if (feeGlobal != lvl.feeOdometer_) {
-            lvl.feeOdometer_ = feeGlobal - lvl.feeOdometer_;
-        }                
+        lvl.feeOdometer_ = feeGlobal - lvl.feeOdometer_;
 
         knockoutFlag = isBuy ?
```

**Why it stops the exploit.** Ambient stores, per tick, the fees that accrued on the far side of it; a tick above the price is initialised with `feeOdometer_ = feeGlobal`, and each crossing flips it to `feeGlobal - feeOdometer_`. A range's fee mileage is the difference of its two ticks' values (`clockFeeOdometer`, computed with unchecked `uint64` arithmetic). The attacker mints a thin range just above the walked-up price, and the +19 tick nudge swap crosses its lower tick before any fee has accrued, so `feeOdometer_ == feeGlobal`. The vulnerable code skipped the flip, leaving `feeGlobal` in place of 0; the range's mileage went "negative", wrapped around, and the harvest paid 57.55 ETH (into the attacker's surplus) plus 33,016.99 USDC on liquidity that had earned almost nothing. With the patch the crossing stores 0, the harvest pays 861,272,209 wei of ETH and 0 USDC, the swap back costs the attacker 41,336.39 USDC, and disbursing the surplus returns 49.51 ETH, less than the 50 ETH deposited. Repaying the 50 WETH flash loan then fails and the whole transaction reverts; Ambient keeps its 106.90 ETH and 95,829.38 USDC.

**Provenance.** The fix is CrocSwap's own commit [`1d4c2ef`](https://github.com/CrocSwap/CrocSwap-protocol/commit/1d4c2efc59ddc59613a481c1c728c013c0c674b0), adopted verbatim for `LevelBook.sol`. That commit also adds bounds on the reward payout in `LiquidityCurve.sol` and changes a knockout boundary comparison in `KnockoutLiq.sol`; those are defence in depth and a separate corner case, and are left out. No official post-mortem for this incident was found. The native-ETH surplus settlement is not the root cause: surplus collateral and `reserveFlags` only provide cheap working capital, and the extra value comes from the harvest of a fee accumulator that wrapped around. The patch leaves `SettleLayer` unchanged and the attack still fails. `crossLevel` is also compiled into Ambient's other swap-capable code (the `CrocSwapDex` main contract and other sidecars); the patch replaces only the HotProxy sidecar, the one this attack's swaps run through. A full redeploy would ship the same one-line change in each of them.

**Verified with Foundry.** Patched source: [patch/src/contracts/mixins/LevelBook.sol](patch/src/contracts/mixins/LevelBook.sol) (compiled into the HotProxy runtime with the on-chain compiler settings; the rebuilt bytecode matches the deployed one before patching). Test: [test/AmbientCrocSwapDex_patch.sol](test/AmbientCrocSwapDex_patch.sol).

```bash
_shared/run_poc.sh 2026-06-AmbientCrocSwapDex_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPool` (control, original code) | PASS: receiver gets 33.721988711712491517 WETH + 55,913.808223 USDC; CrocSwapDex loses the same ETH and USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` reverts on the Balancer repayment; CrocSwapDex ETH 106.903799520015218134 and USDC 95,829.376488 unchanged; receiver gets 0 WETH, 0 USDC |
| `test_patched_swapAndLpFeesStillWork` (functionality) | PASS: an LP mints a range above the price (66.002119 USDC), a trader buys through it with 0.336368 ETH for 544.385618 USDC, the LP harvests 0.088973 USDC + 54,935,484,164,743 wei of fees, then burns the range for 0.040667 ETH |

The PoC's original `testExploit` fails with `CreateCollision` on this fork state (the anvil state already has code at the test's first CREATE address) with or without the patch; the patch test deploys the attacker with CREATE2 instead.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. **Go to the fix** jumps to the `crossLevel` line inside the nudge swap, where the range's lower tick gets odometer 0 instead of `feeGlobal`.

---

## How to reproduce

The PoC runs **offline**: `createSelectFork("http://127.0.0.1:8545", 25_266_404)` points at a local anvil instance whose state is served from the bundled `anvil_state.json`. No public archive RPC is required.

```bash
_shared/run_poc.sh 2026-06-AmbientCrocSwapDex_exp --mt testExploit -vvvvv
```

- EVM: `foundry.toml` sets `evm_version = 'cancun'`; the shared harness boots anvil from `anvil_state.json` and the test forks `http://127.0.0.1:8545` at block `25,266,404`.
- Result: `[PASS] testExploit()` with `WETH profit after Balancer repayment: 33.722565733260544689` and `USDC profit before final router conversion: 55913.808223`.

Expected tail (from [output.txt](output.txt)):

```
Ran 1 test for test/AmbientCrocSwapDex_exp.sol:ContractTest
[PASS] testExploit() (gas: 8248632)
Logs:
  Profit receiver before exploit WETH Balance: 0.000000000000000000
  Profit receiver before exploit USDC Balance: 0.000000
  WETH profit after Balancer repayment: 33.722565733260544689
  USDC profit before final router conversion: 55913.808223
  Profit receiver after exploit WETH Balance: 33.722565733260544689
  Profit receiver after exploit USDC Balance: 55913.808223

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 70.70s (70.06s CPU time)
```

---

*Reference: TenArmor alert — https://x.com/TenArmorAlert/status/2063816231023427861 (Ambient / CrocSwap, Ethereum mainnet, June 2026).*
