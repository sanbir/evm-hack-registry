# UniLend V2 Exploit — The Collateral Check Runs While the Withdrawn USDC Is Still in the Pool

> **Vulnerability classes:** vuln/logic/incorrect-order-of-operations · vuln/logic/incorrect-accounting · vuln/defi/flash-loan-attack

> One-line: an attacker lent flash-loaned USDC as collateral, borrowed the pool's entire stETH balance against it, then withdrew the very same USDC collateral back — because UniLend's per-token health check never accounted for the outstanding stETH debt against the withdrawn collateral — walking away with **60 stETH** for free.

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo does not whole-compile, so this
> PoC was extracted). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [contracts_pool.sol](sources/UnilendV2Pool_c86D25/contracts_pool.sol),
> [contracts_core.sol](sources/UnilendV2Core_7f2E24/contracts_core.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **~60.67 stETH** (≈ $200K at the time) — the entire stETH liquidity of the USDC/stETH pool |
| **Vulnerable contract** | `UnilendV2Pool` logic — [`0xc86D2555F8c360D3C5E8e4364F42c1f2d169330E`](https://etherscan.io/address/0xc86D2555F8c360D3C5E8e4364F42c1f2d169330E#code) (behind proxy [`0x4E34DD25Dbd367B1bF82E1B5527DBbE799fAD0d0`](https://etherscan.io/address/0x4E34DD25Dbd367B1bF82E1B5527DBbE799fAD0d0)) |
| **Core / router** | `UnilendV2Core` — [`0x7f2E24D2394f2bdabb464B888cb02EbA6d15B958`](https://etherscan.io/address/0x7f2E24D2394f2bdabb464B888cb02EbA6d15B958#code) |
| **Victim pool** | USDC ↔ stETH pool (token0 = USDC, token1 = stETH) — `0x4E34DD25Dbd367B1bF82E1B5527DBbE799fAD0d0` |
| **Position NFT** | `UnilendV2Position` `0xc45e4aE09c772D143677280f0a764f34F497677a`, tokenId **115** (held by attacker) |
| **Attacker EOA** | `0x55f5f8058816d5376df310770ca3a2e294089c33` |
| **Attack contract** | `0x3f814e5fae74cd73a70a0ea38d85971dfa6fda21` |
| **Attack tx** | [`0x44037ffc0993327176975e08789b71c1058318f48ddeff25890a577d6555b6ba`](https://etherscan.io/tx/0x44037ffc0993327176975e08789b71c1058318f48ddeff25890a577d6555b6ba) |
| **Chain / block / date** | Ethereum mainnet / 21,608,003 (fork block; attack tx in 21,608,004) / Jan 12, 2025 |
| **Compiler** | Pool `^0.8.2`, Core `^0.8.0` |
| **Bug class** | Wrong order: the health check runs before the tokens leave, so it counts them as collateral |

---

## TL;DR

UniLend checked a user's collateral before it sent out the withdrawn tokens. During the check, these tokens were still in the pool and made all other shares look much more valuable. The attacker had 200 USDC of real collateral. While 60 million USDC were on their way out, this collateral looked like 2.16 million USDC. So the attacker could leave with 60.67 borrowed stETH and all their USDC.

1. The attacker owns a position with about **200 USDC**. They borrow 60M USDC in a flash loan and deposit it
   ([output.txt:1673](output.txt), [output.txt:1826](output.txt)).
2. They borrow all stETH of the pool: **60.67 stETH** ([output.txt:1907](output.txt)). At this moment the loan is safe,
   because 60M USDC are really there.
3. They withdraw the 60M USDC. The pool first removes the shares and then checks the position. But the 60M USDC are still in
   the pool. The remaining 200 USDC look like **2,158,955.96 USDC** ([output.txt:2031-2040](output.txt)).
4. The check passes. The pool sends the 60M USDC ([output.txt:2065](output.txt)).
5. The attacker repays the flash loan and keeps **60.67 stETH**, about $200K ([output.txt:2183](output.txt)).

---

## Background — what UniLend V2 does

Each UniLend pool has two tokens. Here they are USDC and stETH. A user can deposit one token and borrow the other. A
position is an NFT; the attacker used number 115.

When you deposit, you receive shares. The value of a share is:

```
value of one share = (USDC in the pool + USDC that others borrowed) ÷ number of all shares
```

"USDC in the pool" is the real token balance of the contract at this moment.

A position with a loan must stay healthy: the deposited USDC must be worth more than the borrowed stETH. The pool checks this
when a user borrows and when a user withdraws.

---

## The vulnerable code

### 1. The check comes before the transfer

```solidity
if(_amount < 0){                                        // withdraw USDC
    ...
    _burnLPposition(_nftID, tok_amount0, 0);            // 1. remove the shares
    checkHealthFactorLtv1(_nftID);                      // 2. ⚠️ check the position
    transferToUser(token0, payable(_receiver), uint(-_amount));   // 3. only now send the USDC
    ...
}
```
([contracts_pool.sol:609-630](sources/UnilendV2Pool_c86D25/contracts_pool.sol#L609-L630))

### 2. The check uses the current token balance

```solidity
uint tokenBalance0 = IERC20(token0).balanceOf(address(this));     // ⚠️ still includes the 60M USDC
uint _totTokenBalance0 = tokenBalance0.add(_totalBorrow);
_lendBalance0 = getShareValue(_totTokenBalance0, _tm0.totalLendShare, _positionMt.token0lendShare);
```
([contracts_pool.sol:281-285](sources/UnilendV2Pool_c86D25/contracts_pool.sol#L281-L285))

---

## Root cause — why it was possible

**Between step 1 and step 3 the numbers don't fit together.** The shares are already gone, but the USDC is not. The same
money is divided by far fewer shares.

| | Before the withdrawal | During the check | After the withdrawal |
|---|---:|---:|---:|
| USDC in the pool | 60,000,728 | **60,000,728** | 728 |
| All shares (in millions) | 45,075,385 | **4,176** | 4,176 |
| Shares of the attacker (in millions) | 45,071,359 | 150 | 150 |
| Value of the attacker's shares | 60,000,200 USDC | **2,158,956 USDC** | 200 USDC |

The pool made its decision in the middle column. In the right column the position has a debt of about $200K and 200 USDC of
collateral.

The attacker didn't need to change a price. They only needed a large deposit and a few remaining shares.

### What is not the cause

- **A large old deposit in position 115.** A comment in the PoC says "~150M lendShares". This is the raw number. The token has
  6 decimals, so it is 150 shares, worth 200 USDC.
- **The loan itself.** When the attacker borrowed the stETH, 60M USDC of collateral were in the pool. The loan was correct.
- **The withdrawal of stETH uses another check.** To withdraw stETH, the pool looks only at USDC debt
  (`checkHealthFactorLtv0`). This is correct: deposited stETH is not collateral for borrowed stETH.

---

## Preconditions

- A position with a small rest of USDC shares. Anyone can create one.
- A pool where the usual deposits are small compared with the flash loan. This pool had only 729 USDC in it.
- A flash loan of the collateral token.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Amount | Trace |
|---|---|---:|---|
| 1 | Flash loan from Morpho | 60,000,000 USDC | [output.txt:1673](output.txt) |
| 2 | Second flash loan, changed to stETH | 45.788 wstETH = 54.504 stETH | [output.txt:1737-1761](output.txt) |
| 3 | Deposit the USDC | 45,071,208,885,551 shares | [output.txt:1826-1832](output.txt) |
| 4 | Deposit the stETH | 54.504 stETH | [output.txt:1875-1885](output.txt) |
| 5 | Borrow all stETH that was in the pool before | 60.673 stETH | [output.txt:1907-1958](output.txt) |
| 6 | Withdraw the own stETH | 54.504 stETH | [output.txt:1969-2020](output.txt) |
| 7 | **Withdraw the USDC. The check values the rest at 2,158,955.96 USDC = 664.9 stETH** | 60,000,000 USDC | [output.txt:2030-2072](output.txt) |
| 8 | Repay both flash loans | 60,000,000 USDC, 45.788 wstETH | [output.txt:2138-2149](output.txt) |

Step 4 is a small trick. The pool lends only a part of its stETH at once. With the extra 54.5 stETH in the pool, this limit
is high enough to borrow all 60.67.

### Profit / loss accounting

| | stETH | USDC |
|---|---:|---:|
| Borrowed from the pool, never repaid | +60.6729 | |
| Own deposits and flash loans | 0 | 0 |
| **Profit** | **+60.6729** | |

The attacker leaves position 115 behind: a debt of 60.67 stETH and 200 USDC of collateral.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant M as Morpho
    participant P as UniLend pool

    M->>A: flash loan 60M USDC
    A->>P: deposit 60M USDC into position 115
    A->>P: borrow 60.67 stETH
    A->>P: withdraw 60M USDC
    rect rgb(255,235,238)
    P->>P: remove the shares
    P->>P: check: 200 USDC look like 2.16M
    P-->>A: send 60M USDC
    end
    A->>M: repay 60M USDC
    Note over A: keeps 60.67 stETH
```

### The order of the steps

```mermaid
flowchart LR
    subgraph V["Original code"]
        V1["remove shares"] --> V2["check<br/>60M USDC still here"] --> V3["send USDC"]
    end
    subgraph F["Fixed code"]
        F1["remove shares"] --> F2["send USDC"] --> F3["check<br/>200 USDC left: stop"]
    end

    style V2 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style F3 fill:#c8e6c9,stroke:#2e7d32,stroke-width:2px
```

---

## Remediation

1. **Check after the transfer.** Then the check sees the pool as it really will be.
2. **Or subtract the amount in the check.** If the check must stay before the transfer, calculate with
   `balance - amount`.
3. **Save the balance in a variable.** Update this variable together with the shares. Don't use `balanceOf(address(this))` for
   values.
4. **Look for the same order in other functions.** Here `redeem()` has the same problem.
5. **Add a test for the end state.** After every withdrawal, calculate the health of the position again. It must still be
   healthy.

---

## Fix

**Send the withdrawn tokens before checking the position's health.** In `redeemUnderlying()`
and `redeem()` of `UnilendV2Pool`, the transfer to the receiver and the health-factor check
swap places in all four withdraw branches, so the check runs on the pool's balance after the
tokens have left. Nothing else changes: no storage layout, constructor, immutable or interface
change, and the line count is the same.

```diff
             _burnLPposition(_nftID, tok_amount0, 0);
 
-            // check if _healthFactorLtv > 1
-            checkHealthFactorLtv1(_nftID);
-            
             transferToUser(token0, payable(_receiver), uint(-_amount));
+            
+            // check if _healthFactorLtv > 1 on the pool balance after the transfer
+            checkHealthFactorLtv1(_nftID);
             
             rtAmount = -int(tok_amount0);
```

That is the USDC branch of `redeemUnderlying()`, the one the attack goes through. The stETH
branch of `redeemUnderlying()` and both branches of `redeem()` get the same swap (see
[patch/fix.diff](patch/fix.diff)).

**Why it stops the exploit.** `checkHealthFactorLtv1` reads the position's USDC collateral
from `userBalanceOftoken0`, which prices lend shares as
`shares × (USDC.balanceOf(pool) + totalBorrow) / totalLendShare`. In the original code the
final `redeemUnderlying(-60,000,000 USDC)` burns the 60M USDC of lend shares and then runs the
check while those 60M USDC are still in the pool. Position #115's leftover shares are worth
200.000046 USDC, but against the shrunken `totalLendShare` and the still-full balance they are
priced at roughly 2.16M USDC (fork state: 728.9 USDC in the pool, 4,829.9 USDC borrowed), which
covers the ~60.67 stETH debt, so the withdrawal goes through. With the fix the 60M USDC has
already left when the check runs, the leftover shares are priced at their real ~200 USDC, and
the check fails with `Low Ltv HealthFactor1`. The attack cannot repay its 60M USDC flash loan
without that withdrawal, so the whole transaction reverts: the pool keeps its 60.67 stETH and
its 728.9 USDC, and position #115 is left unchanged. The borrow itself is not the bug: with
60M USDC actually in the position, borrowing 60.67 stETH is healthy.

**Provenance.** The cause is the one named by
[SlowMist](https://slowmist.medium.com/analysis-of-the-unilend-hack-90022fa35a54) and
[SolidityScan](https://blog.solidityscan.com/unilend-finance-hack-analysis-5ac7bb71850d):
`redeemUnderlying()` checks the health factor against a pool balance that still contains the
amount being withdrawn, and both recommend updating the balance before the check. UniLend
published no fix and redeployed nothing, so the code change is ours. It also covers `redeem()`,
which has the same check-before-transfer order. Core's `nonReentrant` guard covers the moved
transfer, and a failing check still reverts the whole call. Position #115 held only ~200 USDC of collateral
before the attack; it looked large only because of the stale
balance. The check at line 646 (`checkHealthFactorLtv0` when withdrawing stETH) is correct:
stETH lent is not collateral for a stETH borrow, and the patched pool still runs it.

**Verified with Foundry.** The patched source
([patch/src/contracts/pool.sol](patch/src/contracts/pool.sol)) is compiled with the on-chain
contract's exact compiler settings (it reproduces the deployed bytecode before the change) and
etched over the `UnilendV2Pool` logic at `0xc86D…330E`, which the USDC/stETH pool clone
delegatecalls ([patch/runtime/](patch/runtime/0xc86d2555f8c360d3c5e8e4364f42c1f2d169330e.hex)).
[test/Unilend_patch.sol](test/Unilend_patch.sol) runs the PoC's own `AttackContract` against
both versions:

```bash
_shared/run_poc.sh 2025-01-Unilend_exp --match-path test/Unilend_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsStETH` (control, original code) | PASS: attacker gains 60.672854905837671909 stETH; pool stETH 60.6729 → 0.000000000000000001 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `Low Ltv HealthFactor1`; pool keeps 60.672854905837671913 stETH and 728.895404 USDC, attacker gets 0, position #115 unchanged (200.000046 USDC lend, no debt) |
| `test_patched_borrowerCanOnlyWithdrawFreeCollateral` (functionality) | PASS: lend 1M USDC, borrow 5 stETH; withdrawing all the USDC reverts, withdrawing 500k USDC pays exactly 500,000 USDC |
| `test_patched_lenderCanWithdraw` (functionality) | PASS: a lender with no debt deposits 10 stETH and withdraws it again |

The PoC's own `testExploit()` fails on the local fork state with `CreateCollision` (that state
already has code at the test's first CREATE address), with or without the patch; the patch test
deploys the same `AttackContract` with CREATE2 to avoid it.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" jumps to the moved health check in
`redeemUnderlying()`, where the USDC withdrawal now reverts.

---

## How to reproduce

The PoC runs in this standalone Foundry project (the umbrella DeFiHackLabs repo does not whole-compile):

```bash
_shared/run_poc.sh 2025-01-Unilend_exp -vvvvv
```

- RPC: an **Ethereum mainnet archive** endpoint is required (fork block 21,608,003). `foundry.toml`
  uses an Infura archive endpoint.
- Result: `[PASS] testExploit()` ending with `Attacker After exploit stETH Balance: 60.672854…`.

Expected tail:

```
  Attacker Before exploit stETH Balance: 0.000000000000000000
  Attacker After exploit stETH Balance: 60.672854905837671909

Suite result: ok. 1 passed; 0 failed; 0 skipped
Ran 1 test suite: 1 tests passed, 0 failed, 0 skipped (1 total tests)
```

---

*References: SlowMist post-mortem — https://slowmist.medium.com/analysis-of-the-unilend-hack-90022fa35a54 ;
SlowMist Team thread — https://x.com/SlowMist_Team/status/1878651772375572573 .*
