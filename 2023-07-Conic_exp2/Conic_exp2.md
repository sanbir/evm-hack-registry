# Conic Finance (ETH Omnipool) Exploit — The Reentrancy Check Skipped Exactly the Pools That Needed It

> **Vulnerability classes:** vuln/reentrancy/read-only · vuln/oracle/price-manipulation · vuln/logic/wrong-condition

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many unrelated
> PoCs that do not whole-compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Vulnerable source: [CurveHandlerV3.sol](patch/src/CurveHandlerV3.sol) (patched copy, see [patch/fix.diff](patch/fix.diff) for the original line);
> the vault: [ConicEthPool.sol](sources/ConicEthPool_Bb787d/ConicEthPool.sol).

---

## Key info

| | |
|---|---|
| **Loss** | 1,724.17 ETH, about $3.26M |
| **Vulnerable contract** | `CurveHandlerV3`, function `reentrancyCheck()` — [`0xD775ae26F89bcd89e66485324D8830c0EF1e8B6c`](https://etherscan.io/address/0xD775ae26F89bcd89e66485324D8830c0EF1e8B6c#code) |
| **Vault that lost the money** | `ConicEthPool` (ETH Omnipool) — [`0xBb787d6243a8D450659E09ea6fD82F1C859691e9`](https://etherscan.io/address/0xBb787d6243a8D450659E09ea6fD82F1C859691e9#code) |
| **Curve pools used** | `rETH/ETH` (`0x0f3159811670c117c372428D4E69AC32325e4D0F`), `cbETH/ETH` (`0x5FAE7E604FC3e24fd43A72867ceBaC94c65b404A`), `stETH/ETH` (`0xDC24316b9AE028F1497c275EB9192a3Ea0f67022`) |
| **Attacker EOA** | `0x8d67db0b205e32a5dd96145f022fa18aae7dc8aa` |
| **Attacker contract** | `0x743599ba5cfa3ce8c59691af5ef279aaafa2e4eb` |
| **Attack tx** | `0x8b74995d1d61d3d7547575649136b8765acb22882960f0636941c44ec7bbe146` |
| **Chain / block / date** | Ethereum mainnet / fork at 17,740,954 / July 21, 2023 |
| **Compiler** | ConicEthPool: Solidity 0.8.17 (PoC harness built with 0.8.34) |
| **Bug class** | Read-only reentrancy: the vault reads a Curve pool in the middle of a withdrawal, when its numbers are wrong |

> This is the **second** Conic Finance incident on July 21, 2023 (the ETH Omnipool drain). It is
> distinct from the same-day CNC/ETH read-only-reentrancy incident. The figures here are the ones
> mechanically reproduced by this PoC.

---

## TL;DR

Conic's vault holds pool tokens of Curve. To know their price, it reads the balances of the Curve pool. When somebody takes
liquidity out of a Curve pool, the pool sends the ETH **before** it has updated all its numbers. For a short moment the numbers
are wrong, and the receiver of the ETH can do something in this moment. Conic knew this danger and had a check. **But the
check looked only at pools with "native ETH" in their coin list. The rETH and cbETH pools list WETH, although they also pay
out ETH.** So the check did nothing there.

1. The attacker borrows a lot of ETH-like coins and deposits 8,498 WETH into the vault, at a fair price.
2. They take a small amount of liquidity out of the rETH/ETH pool ([output.txt:12711](output.txt)). The pool sends them 0.99 ETH
   and is not finished yet.
3. In this moment they call `ConicPool.withdraw()` ([output.txt:12726](output.txt)). The oracle values one rETH/ETH pool token at
   **$13,263 instead of about $3,921** ([output.txt:12864](output.txt)).
4. The vault pays **9,315.17 WETH for 6,292.03 shares**: 1.48 WETH for a share that is worth 1.00 ([output.txt:13747](output.txt)).
5. They withdraw the rest, swap back, repay all loans and keep **1,724.17 ETH**.

> On the same day another vault of Conic, for crvUSD, was attacked too, through a different bug.

---

## Background — what the Conic ETH Omnipool does

Users give WETH to the vault. The vault puts it into three Curve pools: stETH/ETH, rETH/ETH and cbETH/ETH. Users get shares,
called cncETH.

```
value of a share = (WETH in the vault + value of all Curve pool tokens) / number of shares
```

The value of a Curve pool token comes from Conic's oracle. It takes the current balances of the pool, multiplies them with
the prices of the coins and divides by the number of pool tokens.

**Read-only reentrancy.** Curve pools have a lock: while one call runs, nobody can start another trade in the same pool. But the lock
doesn't stop anybody from **reading** the pool. If another contract reads it in the middle of a call, it can get wrong numbers.

---

## The vulnerable code

### 1. The check with the wrong shortcut

```solidity
/// @dev Reverts if it is in reentrancy
function reentrancyCheck(address _curvePool) external override {
    if (!_isETH(_curvePool)) return;                    // ⚠️ skips the rETH and cbETH pools
    require(!isReentrantCall(_curvePool), "CurveHandler: reentrant call");
}

function _isETH(address pool) internal view returns (bool) {
    return controller.curveRegistryCache().hasCoinDirectly(pool, _ETH_ADDRESS);   // the placeholder 0xEeee…
}
```
(the removed line is in [patch/fix.diff](patch/fix.diff); the rest in [CurveHandlerV3.sol](patch/src/CurveHandlerV3.sol))

### 2. The vault uses the price for its shares

```solidity
function _exchangeRate(uint256 totalUnderlying_) internal view returns (uint256) {
    uint256 lpSupply = lpToken.totalSupply();
    if (lpSupply == 0 || totalUnderlying_ == 0) return ScaledMath.ONE;
    return totalUnderlying_.divDown(lpSupply);
}
```
([ConicEthPool.sol:303-308](sources/ConicEthPool_Bb787d/ConicEthPool.sol#L303-L308))

### 3. What the attacker does when the ETH arrives

```solidity
receive() external payable {
    ...
    } else if (msg.sender == vyperContract1) {          // the rETH/ETH pool
        ConicPool.withdraw(6_292_026 * 1e15, 0);
    }
}
```
([test/Conic_exp2.sol:149-158](test/Conic_exp2.sol#L149-L158))

---

## Root cause — why it was possible

**The developers thought: a pool can call back only if ETH is in its coin list.** This is true for old Curve pools. They list the
placeholder address `0xEeee…` for ETH. Newer Curve pools list **WETH**, but the user can choose `use_eth = true`, and then the pool
sends real ETH. The trace shows the vault asking for the placeholder, getting `false` and checking nothing
more ([output.txt:13759-13767](output.txt)).

What the oracle sees in the middle of `remove_liquidity`:

| rETH/ETH pool | Before | In the middle |
|---|---|---|
| Pool tokens | normal | already destroyed |
| ETH balance | normal | already smaller |
| rETH balance | normal | **not yet smaller** |
| Price of one pool token | $3,921.44 ([output.txt:12304](output.txt)) | **$13,263.33** ([output.txt:12864](output.txt)) |

The number of pool tokens is already small, but the rETH is still there. So each token seems to own more than it does.

### What is not the cause

- **The limit of 2% for unbalanced pools.** An older version of this page said that the attacker stayed just inside this
  limit. The attacker did unbalance the pools with swaps, and this makes the wrong price stronger. But without the callback
  the price is normal again: $3,984.49 for the second withdrawal ([output.txt:14065](output.txt)).
- **`handleDepeggedCurvePool()`.** Anyone could call it. The attacker used it in the same way, in the middle of two other
  withdrawals ([output.txt:11401](output.txt), [output.txt:12049](output.txt)). There it saw wrong prices too and believed that these
  coins had lost their value. This decides which pool the vault empties first. It isn't enough for the theft.
- **A missing lock in Conic's own functions.** The attacker didn't enter Conic twice. They entered Conic while **Curve** was busy.

---

## Preconditions

- The vault holds tokens of a Curve pool that lists WETH and can pay out ETH.
- The oracle reads the pool's balances directly.
- Large amounts of rETH, cbETH, stETH and WETH for one transaction. Aave and Balancer lend them.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Result | Trace |
|---|---|---|---|
| 1 | Three flash loans, one inside the other | 20,000 stETH, 850 cbETH; 20,550 rETH, 3,000 cbETH and 28,504.2 WETH | [output.txt:1674](output.txt), [output.txt:1693](output.txt), [output.txt:1709](output.txt) |
| 2 | Seven deposits of 1,214 WETH, with small swaps between them | −8,498 WETH, +8,478.05 cncETH (1.0023 WETH each) | from [output.txt:1747](output.txt) |
| 3 | Take liquidity out of stETH/ETH; **in the callback** `handleDepeggedCurvePool` | the vault gives this pool the weight 0 | [output.txt:11381-11401](output.txt) |
| 4 | The same with cbETH/ETH | weight 0 | [output.txt:12034-12049](output.txt) |
| 5 | Swap a lot of rETH into the rETH/ETH pool | the pool is unbalanced | — |
| 6 | Take liquidity out of rETH/ETH with `use_eth = true` | the pool sends 0.99 ETH | [output.txt:12711-12725](output.txt) |
| 7 | **In the callback: `withdraw(6,292.03 cncETH)`** | **+9,315.17 WETH** (1.48 each) | [output.txt:12726-13747](output.txt) |
| 8 | Withdraw the other 2,186.02 cncETH | +982.90 WETH (0.45 each) | [output.txt:13927-14978](output.txt) |
| 9 | Swap back and repay the loans | — | — |
| 10 | Change the rest into ETH | **1,724.17 ETH** | [output.txt:15392](output.txt) |

The attacker paid 8,498 WETH into the vault and took out 10,298.07 WETH. In step 8 a share brings only 0.45 WETH, because the
vault had already lost so much.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant C as Curve rETH/ETH pool
    participant V as Conic vault
    participant O as Oracle

    A->>V: deposit 8,498 WETH
    A->>C: remove_liquidity(use_eth = true)
    C->>C: destroy pool tokens
    C->>A: send 0.99 ETH
    rect rgb(255,235,238)
    Note over C: rETH balance not updated yet
    A->>V: withdraw(6,292 shares)
    V->>O: price of the pool token?
    O->>C: read balances
    O-->>V: $13,263 instead of $3,921
    V-->>A: 9,315 WETH
    end
    C->>C: update the rETH balance
```

### Which pools the check looked at

```mermaid
flowchart TD
    P["Is this Curve pool in the middle of a call?"] --> Q{"Does its coin list contain<br/>0xEeee... ?"}
    Q -- "Yes: stETH/ETH" --> C["Check the lock"]
    Q -- "No: rETH/ETH, cbETH/ETH" --> S["Return, no check"]
    S --> X["But these pools can<br/>send ETH too"]

    style Q fill:#fff3e0,stroke:#ef6c00
    style C fill:#c8e6c9,stroke:#2e7d32
    style S fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style X fill:#ffcdd2,stroke:#c62828
```

---

## Remediation

1. **Check the lock of every pool**, without a shortcut. See the Fix section.
2. **Check before you read the price**, and in every function that uses it. A check at the end also works, because the whole
   transaction then fails.
3. **Use a price that is less sensitive**: `get_virtual_price()` and the prices of the coins. This helps, but it doesn't
   replace the check. In some Curve pools this number is also wrong in the middle of a call.
4. **Test assumptions about other protocols with a real call.** One test with `use_eth = true` would have shown that the rETH
   pool sends ETH.
5. **Limit how much the share price can change in one transaction.** A jump of 48% should stop the vault.

---

## Fix

**Probe every Curve pool's reentrancy lock, not only pools listed with native ETH.**
`CurveHandlerV3.reentrancyCheck()` loses its first line, the early return for pools the Curve
registry does not list with the `0xEeee…` native-ETH placeholder. Nothing else changes: no storage,
no interface, and the now-unused `_isETH(address)` helper stays in place. This is the
`reentrancyCheck()` Conic shipped in its relaunched protocol
([CurveHandler.sol](https://github.com/ConicFinance/protocol/blob/90f905ca29/contracts/CurveHandler.sol#L162-L167)).

```diff
     /// @dev Reverts if it is in reentrancy
     /// @param _curvePool Curve pool to validate
     function reentrancyCheck(address _curvePool) external override {
-        if (!_isETH(_curvePool)) return;
         require(!isReentrantCall(_curvePool), "CurveHandler: reentrant call");
     }
```

**Why it stops the exploit.** The PoC's decisive step is not the swaps themselves but a
**read-only reentrancy**: `interactWithVyperContract1()` calls the rETH/ETH pool's
`remove_liquidity(..., use_eth=true)`, the pool sends ETH to the attacker *after* burning the LP and
cutting its WETH balance but *before* reducing its rETH balance and `D`, and the attacker's
`receive()` calls `ConicPool.withdraw(6,292.026 cncETH)` at that moment, while Conic's oracle
overprices the pool's LP token. `withdraw()` ends with `_reentrancyCheck()`, which asks the handler
about every Omnipool pool, but the rETH/ETH and cbETH/ETH v2 pools list WETH, not `0xEeee…`, so the
original handler returned without probing them (the trace shows
`hasCoinDirectly(rETH/ETH, 0xEeee…) → false` and nothing else). With the line deleted, the handler
runs `isReentrantCall()` on rETH/ETH, the pool's lock is held, and the nested `withdraw()` reverts
with `CurveHandler: reentrant call`; the PoC's `remove_liquidity` wrapper re-throws it as
`Remove liquidity from Vyper contract not successful` and the whole attack unwinds. On the original
code the same run leaves the attacker 1,724.17 ETH and cuts the Omnipool's `totalUnderlying()` from
3,416.51 to 1,536.66 WETH while the cncETH supply ends where it started (3,408.79), so the other
depositors' shares lose ≈1,880 WETH of backing; patched, the attacker ends with 0 and the Omnipool keeps 3,416.51 WETH.

**Provenance.** The fix Conic shipped. Conic's
[post-mortem](https://medium.com/@ConicFinance/post-mortem-eth-and-crvusd-omnipool-exploits-c9c7fa213a3d)
attributes the ETH Omnipool loss to a bypassed reentrancy check: the check assumed Curve v2 ETH
pools list native ETH as `0xEeee…`, but they list WETH. Conic's relaunched repository (initial
commit `90f905ca29`, 26 July 2023) carries the same `CurveHandler` with `reentrancyCheck()` reduced to
the single `require`; this patch takes only that line deletion and applies it to the verified
`CurveHandlerV3` at
[`0xD775ae26F89bcd89e66485324D8830c0EF1e8B6c`](https://etherscan.io/address/0xD775ae26F89bcd89e66485324D8830c0EF1e8B6c#code).
The 2% imbalance band
and `handleDepeggedCurvePool` are part of how the attacker set the pools up, but the
over-redemption happens because `withdraw()` was re-entered from the rETH/ETH pool's ETH callback
and the reentrancy guard that should have caught it was skipped. Pricing Curve LP tokens with
`get_virtual_price()` is sound hardening, but it is not what Conic shipped.

**Verified with Foundry.** The patched source is
[patch/src/CurveHandlerV3.sol](patch/src/CurveHandlerV3.sol); its runtime,
[patch/runtime/0xd775ae26f89bcd89e66485324d8830c0ef1e8b6c.hex](patch/runtime/0xd775ae26f89bcd89e66485324d8830c0ef1e8b6c.hex),
is that file compiled with the settings that reproduce the on-chain bytecode (solc 0.8.17,
optimizer 200 runs) with the on-chain `controller` immutable carried over.
[test/Conic_exp2_patch.sol](test/Conic_exp2_patch.sol) etches it over the handler and runs the
PoC's attack unchanged (moved into its own contract). `anvil_state.json` stores the Curve v2
pool implementation `0xa85461…fba10` with zero bytes past its real end (23,839 instead of 23,818
bytes); that Vyper code reads its WETH address from the end of its own code, so offline every run
of this folder, the original `testExploit` included, reverts with `pool is not balanced`. The test
trims the code back to its on-chain length in `setUp()` and changes nothing else.

```bash
_shared/run_poc.sh 2023-07-Conic_exp2 --match-path test/Conic_exp2_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_reentrantWithdrawDrainsOmnipool` (control, original code) | PASS: attacker 1,724.17 ETH; Omnipool `totalUnderlying` 3,416.51 → 1,536.66 WETH, cncETH supply unchanged |
| `test_vulnerable_reentrancyCheckSkipsRethPool` (control, original code) | PASS: `reentrancyCheck(rETH/ETH)` returns normally from inside the pool's `remove_liquidity` ETH callback |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts (`CurveHandler: reentrant call` inside, re-thrown by the PoC's wrapper); attacker 0 ETH, `totalUnderlying` stays 3,416.51 WETH, cncETH supply unchanged |
| `test_patched_reentrancyCheckRejectsCallInsideRethCallback` (fix point) | PASS: inside the rETH/ETH callback the check reverts with `CurveHandler: reentrant call`; outside any callback it passes for all three Omnipool pools |
| `test_patched_depositAndWithdrawStillWork` (functionality) | PASS: an honest user deposits 100 WETH (99.77 cncETH) and withdraws 99.91 WETH; both calls run the check on every pool |

This page has no EVM Playground replay (no Playground bundle for this folder), so there is no
**Patched** mode here; the fix is verified with Foundry only.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many
unrelated PoCs that fail `forge test`'s whole-project build):

```bash
_shared/run_poc.sh 2023-07-Conic_exp2 --mt testExploit -vvvvv
```

- RPC: an **Ethereum mainnet archive** endpoint is required (the fork pins block 17,740,954).
- Result: `[PASS] testExploit()` — attacker ETH balance goes from 0 to **1,724.17 ETH**.

Expected tail:

```
emit log_named_decimal_uint(key: "Attacker balance of ETH after exploit", val: 1724174518058922489718 [1.724e21], decimals: 18)

Suite result: ok. 1 passed; 0 failed; 0 skipped
Ran 1 test suite: 1 tests passed, 0 failed, 0 skipped (1 total tests)
```

---

*References: DeFiHackLabs PoC header (Total Lost ~$3M); BlockSec analysis —
https://twitter.com/BlockSecTeam/status/1682346827939717120 ; SlowMist Hacked — https://hacked.slowmist.io/ .*
