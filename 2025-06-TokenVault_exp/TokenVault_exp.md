# Gangster Finance WBNB Vault Exploit — After 554 Days Without a Payout, the Vault Paid Out 16 Times Its Dividend Pool
> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/missing-check · vuln/defi/reward-accounting
> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at [this project folder](.). Full verbose trace: [output.txt](output.txt). Vulnerable contract source is **verified** on BscScan (compiler `v0.5.17+commit.d19bba13`, no proxy) and was fetched into [sources/TokenVault_5b68Ef/TokenVault.sol](sources/TokenVault_5b68Ef/TokenVault.sol).
---
## Key info
| | |
|---|---|
| **Loss** | ~3,226.51 USD (4.9836 WBNB) — attacker before 1.4702 WBNB, after 6.4538 WBNB |
| **Vulnerable contract** | TokenVault (Gangster Finance "OG Vault") — [`0x5b68EfE78D9951a8C347A5Dc807998c40934CD14`](https://bscscan.com/address/0x5b68EfE78D9951a8C347A5Dc807998c40934CD14#code) |
| **Attacker EOA** | [`0xc49F2938327aa2cDc3F2f89Ed17b54B3671F05DE`](https://bscscan.com/address/0xc49F2938327aa2cDc3F2f89Ed17b54B3671F05DE) |
| **Attack contract** | [`0x96cFc7fd01fCF3A3b6eE4891b4D2B7e0A951AD70`](https://bscscan.com/address/0x96cFc7fd01fCF3A3b6eE4891b4D2B7e0A951AD70) (PoC uses a fresh deploy) |
| **Attack tx** | [`0x3de562f2fdaeb379ccbe8d244a56189db2a0f91410cd0f464274e51e4518e555`](https://bscscan.com/tx/0x3de562f2fdaeb379ccbe8d244a56189db2a0f91410cd0f464274e51e4518e555) |
| **Chain / block / date** | BNB Chain (BSC) / fork block 51,783,614 / 2025-06-20 |
| **Compiler** | `v0.5.17+commit.d19bba13`, optimizer disabled, runs 200, no proxy |
| **Bug class** | Missing limit: dividends grow with time without an end, so the vault promises more WBNB than the dividend pool has |

## TL;DR

This vault pays **3% of its dividend pool per day** to its stakers. It calculates `pool × 3% × days since the last payout`, **without an
upper limit**. The last payout was 554 days ago. `554 × 3% = 1662%`. So the vault promised more than 16 times the WBNB in the pool. The
deposits of the other stakers paid for it.

1. The attacker borrows 4 WBNB with a flash swap.
2. They give 2 WBNB to the dividend pool as a present and deposit 1.1141 WBNB ([output.txt:1625-1651](output.txt)). Now the pool has
   2.1075 WBNB.
3. The deposit starts the payout. The vault hands out **35.03 WBNB**. The attacker has 20.6% of the shares.
4. They take their deposit and the dividends: **8.1081 WBNB** ([output.txt:1684](output.txt)).
5. They repay 4.0104 WBNB and keep **4.9836 WBNB** ([output.txt:1720](output.txt)). The vault is empty.

---

## Background — what TokenVault does

Gangster Finance has vaults for different tokens. This one is for WBNB. You deposit WBNB and get shares. Buying and leaving cost a fee
of 10%. The fees are the income of the stakers. One fifth is paid at once. The rest goes into the **dividend pool**
(`dripPoolBalance`), and 3% of the pool per day are paid out.

Anyone can also give WBNB to the pool with `donate()`.

The payout is calculated in `distribute()` when somebody uses the vault. It looks at the time since the last payout.

---

## The vulnerable code

```solidity
uint256 share = dripPoolBalance.mul(dripRate).div(100).div(24 hours);     // 3% per day, per second
uint256 profit = share * _currentTimestamp.safeSub(lastPayout);           // ⚠️ 554 days: 16.6 × the pool

// Subtract from drip pool balance and add to all user earnings
dripPoolBalance = dripPoolBalance.safeSub(profit);                        // ⚠️ stops at 0, no error
profitPerShare_ = SafeMath.add(profitPerShare_, (profit * magnitude) / currentTotalStaked);  // ⚠️ but all of it is promised
```
([TokenVault.sol:499-504](sources/TokenVault_5b68Ef/TokenVault.sol#L499-L504))

This `safeSub` returns 0 when the result would be negative. It doesn't stop. So the vault didn't notice that the money was missing.

---

## Root cause — why it was possible

**The vault takes at most 100% from the pool, but it promises 1662%.**

| | WBNB |
|---|---:|
| Dividend pool before the attack | 0.0184 |
| + the attacker's present | 2.0000 |
| + 80% of the attacker's fee | 0.0891 |
| **Dividend pool at the payout** | **2.1075** |
| `3% per day × 554 days` | × 16.6 |
| **Promised to the stakers** | **35.03** |
| The attacker's part, 20.6% | about 7.2 |

The pool was almost empty before. The attacker filled it, because the vault multiplies each WBNB in it by 16.6. So a present of
2 WBNB brings back about 6.8.

### What is not the cause

- **The order of the steps in `_depositTokens()`.** An older version of this page said that new shares get an old value and so earn
  too much. This order only decides who shares in the payout. With the correct amount, the attacker would get 20.6% of
  2.1 WBNB. This is less than their present.
- **`donate()`.** Without the wrong multiplier, a donation only costs money.
- **The flash swap.** It only gives the money for a few seconds.

---

## Preconditions

- Nobody has used the vault for more than 33 days. From then on, the payout is higher than the pool. Here it was 554 days.
- The vault holds deposits of other stakers: 4.9967 WBNB.
- The attacker has about 3.1 WBNB for a moment. A flash swap is enough.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Amount (WBNB) | Trace |
|---|---|---:|---|
| 1 | Flash swap from the WBNB/USDT pair | +4.0000 | [output.txt:1612](output.txt) |
| 2 | **`donate(2)`** | −2.0000 | [output.txt:1625-1631](output.txt) |
| 3 | **`depositTo()`**: 1.00269 shares, fee 10% | −1.1141 | [output.txt:1637-1651](output.txt) |
| 4 | Inside `depositTo()`: the payout for 554 days | — | [output.txt:1654](output.txt) |
| 5 | **`resolve()`**: give the shares back, fee 10% | 0.9024 to collect | [output.txt:1672](output.txt) |
| 6 | **`harvest()`** | **+8.1081** | [output.txt:1684](output.txt) |
| 7 | Repay the flash swap | −4.0104 | [output.txt:1700](output.txt) |
| 8 | Send the rest to the attacker | **4.9836** | [output.txt:1720](output.txt) |

**Result:** the vault falls from 4.9967 to 0.0027 WBNB. The attacker's balance grows from 1.4702 to 6.4538 WBNB
([output.txt:1564-1565](output.txt)).

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant P as WBNB/USDT pair
    participant A as Attacker
    participant V as TokenVault

    P->>A: 4 WBNB (flash swap)
    A->>V: donate(2 WBNB)
    A->>V: depositTo(1.1141 WBNB)
    V-->>A: 20.6% of all shares
    rect rgb(255,235,238)
    Note over V: last payout 554 days ago<br/>pool: 2.1 WBNB<br/>promised: 35.03 WBNB
    end
    A->>V: resolve() and harvest()
    V-->>A: 8.1081 WBNB, partly other stakers' deposits
    A->>P: 4.0104 WBNB
```

### What the attacker's present is worth

```mermaid
flowchart TD
    A["Present: 2 WBNB"] --> B{"Payout for 554 days"}
    B -- "original: × 16.6" --> X["33 WBNB promised"]
    X --> X2["20.6% go to the attacker:<br/>about 6.8 WBNB"]
    B -- "fixed: at most the pool" --> G["At most 2 WBNB"]
    G --> G2["20.6% go to the attacker:<br/>about 0.4 WBNB, a loss"]

    style B fill:#fff3e0,stroke:#ef6c00
    style X fill:#ffcdd2,stroke:#c62828
    style X2 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style G fill:#c8e6c9,stroke:#2e7d32
    style G2 fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Never pay out more than the pool has.** One line is enough. See the Fix section.
2. **Don't use a subtraction that hides errors.** If a result would be negative, the vault should stop.
3. **Calculate the payout before new shares are created.** Then a new staker gets nothing for the time before the deposit.
4. **Limit the time for one payout**, for example to one day.
5. **Check all copies.** Several vaults had the same code, and they were attacked in the same week.

---

## Fix

**Never drip more than `dripPoolBalance` into `profitPerShare_`.** `distribute()` now clamps the
time-based drip to the pool it is drawn from, so after a long idle period it releases at most the
whole pool, and every dividend credited to stakers is backed by WBNB that is really in
`dripPoolBalance`. One added line; no storage layout change, no interface change, no constructor
change. A drip smaller than the pool (under ~33 idle days at 3%/day) is unchanged.

```diff
             // Calculate shares and profits...
             uint256 share = dripPoolBalance.mul(dripRate).div(100).div(24 hours);
             uint256 profit = share * _currentTimestamp.safeSub(lastPayout);
+            if (profit > dripPoolBalance) profit = dripPoolBalance; // FIX: never release more than the pool holds
             
             // Subtract from drip pool balance and add to all user earnings
             dripPoolBalance = dripPoolBalance.safeSub(profit);
```

**Why it stops the exploit.** At the fork block `lastPayout` is 47,870,233 s (~554 days) old and
`dripRate` is 3 (%/day). The `distribute()` run by the attacker's `depositTo()` therefore computes
`share × elapsed` = 35.03 WBNB against a pool of only 2.1075 WBNB (0.0184 already there, the 2.0
WBNB donation, and 0.0891 WBNB of the deposit fee). The original code floors `dripPoolBalance` at 0
but still adds the full 35.03 WBNB to `profitPerShare_`, and the attacker's 1.00269 of 4.8745
shares (20.6%) are credited about 7.2 WBNB of it. That credit is not backed by the pool: it is paid
out of the other stakers' WBNB, which is why the vault falls from 4.9967 to 0.0027 WBNB in the
vulnerable run. With the clamp only the real 2.1075 WBNB is released, the attacker's share of it is
about 0.43 WBNB, and `harvest()` pays 1.3359 WBNB in total (0.9024 of unstaked principal plus that
drip) instead of 8.1081. The PoC's own check `require(... == HARVESTED_WBNB, "unexpected harvest")`
then reverts and the flash swap unwinds; without that check the attacker would hold 2.2218 WBNB
against the 4.0104 WBNB it owes the pair. `TokenVault` keeps its 4.9967 WBNB.

**Provenance.** No post-mortem, fix commit or patched redeploy of this `TokenVault` was found. The
only public notes are Defimon alerts ([post 1324](https://t.me/defimon_alerts/1324) says Gangster
Finance fell to the same bug as the Bankroll Network exploit of the day before). The patch is
derived from the fork-block state above, and is the code form of Remediation item 1 (bound the drip
release per call). It is the same one-line clamp as this registry's patch for the identical
`TokenVault` source attacked in `2025-06-Gangsterfinance_exp` and
for the BankrollNetworkStack stale-drip incidents of the same week. The profit does not
come from the ordering in `_depositTokens()`: a
deposit pinned to the current `profitPerShare_` and then sharing a correctly sized release would
give the attacker back only 20.6% of a 2.1 WBNB pool, less than it donated. It comes from the
unclamped `distribute()` crediting 16.6 times the pool after the long idle period. The other
Remediation items (settling the drip before minting, a time limit per payout) address
just-in-time capture of an honest pool, a separate design question this minimal fix leaves as it is.

**Verified with Foundry.** The patched source ([patch/src/TokenVault.sol](patch/src/TokenVault.sol))
is compiled with the on-chain contract's exact compiler settings (v0.5.17, optimizer off) and
etched over the live `TokenVault` at the fork block
([patch/runtime/](patch/runtime/0x5b68efe78d9951a8c347a5dc807998c40934cd14.hex)).
[test/TokenVault_patch.sol](test/TokenVault_patch.sol) runs the same attack against both versions
(the attack contract is deployed with CREATE2, because the committed fork state already has code at
the test contract's first CREATE address):

```bash
_shared/run_poc.sh 2025-06-TokenVault_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsVault` (control, original code) | PASS: attacker profit 4.983636659505117400 WBNB; vault WBNB 4.996696 → 0.002659 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `unexpected harvest`; attacker gains 0, vault keeps 4.996696060609216469 WBNB, pair, pool and `lastPayout` unchanged |
| `test_patched_selfFundedAttackLoses` (same vault steps, own 4 WBNB) | PASS: harvests 1.335936 WBNB, ends with 2.221836 WBNB (1.788564 short of the repayment); vault ends with 6.774860 WBNB |
| `test_patched_depositDripAndHarvestStillWork` (vault still works) | PASS: a 1-day drip releases exactly 3% of the pool, harvest pays the dividends, unstaking returns 0.81 WBNB of principal for 0.9 shares |

`testExploit` in the original `test/TokenVault_exp.sol` currently fails with `CreateCollision`
(the committed `anvil_state.json` already has code at the address it deploys its attack contract
to), with or without the patch test; the control above runs the same attack from a CREATE2 address.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `distribute()`. "Go to the fix" jumps to the clamp, where the 35.03
WBNB stale drip is cut to the 2.1075 WBNB pool.

---

## How to reproduce
The PoC runs **fully offline** via the shared anvil harness from the committed `anvil_state.json` — no RPC needed. From the registry root:

```bash
_shared/run_poc.sh 2025-06-TokenVault_exp -vvvvv
```

- **Chain / fork block:** BNB Chain (BSC), fork block `51_783_614` (`vm.createSelectFork` against the local anvil at `127.0.0.1:8546`, `vm.roll(51_783_615)`, `vm.warp(1_750_419_729)`).
- **Expected result:** `[PASS] testExploit()` [output.txt:1562], with the attacker WBNB balance lines:
  - `Attacker Before exploit WBNB Balance: 1.470196912493979165` [output.txt:1564, 1594]
  - `Attacker After exploit WBNB Balance: 6.453833571999096565` [output.txt:1565, 1740]
- **Assertions** in the test pin the exact historical numbers: net profit `== 4.983636659505117400 WBNB` (`HISTORICAL_PROFIT`), harvest `== 8.108136659505117400 WBNB` (`HARVESTED_WBNB`), flash repayment `== 4.0104 WBNB` (`FLASH_WBNB_REPAY`), and minted shares `== 1.00269 WBNB` (`HISTORICAL_SHARE_BALANCE`) — all confirmed against the trace.
- The local run is **green** (`1 passed; 0 failed`), so the exploit is mechanically reproduced end-to-end against the committed fork state.

*Reference: [defimon_alerts (Telegram)](https://t.me/defimon_alerts/1325). Related BUSD TokenVault incident tx: [0x00e5c8e39eece020ad21d965402d2f9248f0a6ab62030830b12f9823c2b6d763](https://bscscan.com/tx/0x00e5c8e39eece020ad21d965402d2f9248f0a6ab62030830b12f9823c2b6d763).*
