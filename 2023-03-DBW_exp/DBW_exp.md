# DBW Finance Exploit — LP Pledged One Second Ago Is Paid for the Last Two Days

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/missing-state-update

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the main DeFiHackLabs repo contains several unrelated PoCs that do not compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [TransparentUpgradeableProxy](sources/TransparentUpgradeableProxy_BF5BAe/) (the DBW token proxy at `0xBF5BAe…`) and [PancakePair](sources/PancakePair_69D415/). The proxy runs the DBW implementation [`0xb9EA86…5C629`](https://bscscan.com/address/0xb9EA86Ca6EE0b2f4030c26aB54b6C5eb62d5C629#code), which is verified. A copy with the fix is in [patch/src/DBW.sol](patch/src/DBW.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **+21,699.52 USDT** attacker profit (the PoC logs the full ending USDT balance; the attacker keeps 21,699.52 USDT after repaying all flash-loans). |
| **Vulnerable contract** | DBW token (proxy) — [`0xBF5BAea5113e9EB7009a6680747F2c7569dfC2D6`](https://bscscan.com/address/0xBF5BAea5113e9EB7009a6680747F2c7569dfC2D6), implementation [`0xb9EA86Ca6EE0b2f4030c26aB54b6C5eb62d5C629`](https://bscscan.com/address/0xb9EA86Ca6EE0b2f4030c26aB54b6C5eb62d5C629#code), function `pledge_lp()` |
| **Victim pool** | DBW/USDT PancakeSwap pair — [`0x69D415FBdcD962D96257056f7fE382e432A3b540`](https://bscscan.com/address/0x69D415FBdcD962D96257056f7fE382e432A3b540); the protocol's dividend reserve (DBW payouts). |
| **Attack tx** | [`0x3b472f87…18525607`](https://bscscan.com/tx/0x3b472f87431a52082bae7d8524b4e0af3cf930a105646259e1249f2218525607) |
| **Chain / block / date** | BSC / fork block **26,745,691** / March 24, 2023 |
| **Compiler** | Implementation: Solidity v0.8.17. Proxy: Solidity v0.8.x (`TransparentUpgradeableProxy`). |
| **Bug class** | Missing checkpoint: `pledge_lp()` raises the balance that earns income, but doesn't first pay for the past and restart the clock |

References: [BeosinAlert](https://twitter.com/BeosinAlert/status/1639655134232969216) · [AnciliaInc](https://twitter.com/AnciliaInc/status/1639289686937210880). Similar flaws: [GDS (2023-01)](https://github.com/SunWeb3Sec/DeFiHackLabs/tree/main#20230103---gds---business-logic-flaw), [RL Token (2022-10)](https://github.com/SunWeb3Sec/DeFiHackLabs/tree/main#20221001-rl-token---incorrect-reward-calculation).

---

## TL;DR

DBW paid income on pledged LP tokens. The formula was: your balance now × the time since your last claim. When a user pledged more LP, DBW raised the balance but didn't restart the clock. So the attacker let the clock run for two days with nothing pledged, then pledged a huge amount and claimed at once. DBW paid for two days that never happened. They did this 18 times with the same LP.

1. The attacker borrows USDT with five flash loans, buys DBW and creates **2,110,989 LP**
   ([output.txt:207](output.txt#L207)).
2. A new helper contract calls `getStaticIncome()`. It owns nothing, so it is paid nothing, but its clock starts
   ([output.txt:224-227](output.txt#L224)).
3. Two days pass. The helper then pledges all the LP and claims right away
   ([output.txt:234](output.txt#L234), [output.txt:259](output.txt#L259)). It receives **25,619 DBW**
   ([output.txt:261](output.txt#L261)).
4. It takes the LP back and returns it. The next helper does the same. Eighteen helpers receive **523,679 DBW**.
5. The attacker sells the DBW, repays the loans and keeps **21,699.52 USDT** ([output.txt:6](output.txt#L6)).

---

## Background — how DBW pays income

A user can pledge DBW/USDT LP tokens in the DBW token contract. DBW stores the value of the pledged LP, measured in DBW,
and pays "static income" on it.

For each user the contract saves the time of the last claim, `_staticsTime`. The income is:

> balance now × seconds since the last claim × rate

This is correct only if the balance didn't change during that time. If it does change, the contract must first pay for
the past at the old balance and restart the clock. That step is called a **checkpoint**.

| Item | Value | Source |
|---|---:|---|
| Pair after the attacker's first purchase (800,000 USDT) | 1,086,839 USDT / 645,228 DBW | [output.txt:144](output.txt#L144) |
| Pair after the attacker adds liquidity | 4,019,768 USDT / 2,334,195 DBW | [output.txt:199](output.txt#L199) |
| LP of the attacker / all LP | 2,110,989 / 2,917,440 (72%) | [output.txt:207](output.txt#L207), [output.txt:247](output.txt#L247) |
| Income for a user with pledged LP | 22% of the balance per 29 days | `staticIncome()` |

---

## The vulnerable code

```solidity
function pledge_lp (uint256 count) public{
    require(!Address.isContract(msg.sender),"the address is contract");
    require(count > 0,"count > 0");
    // ⚠️ missing here: pay income for the past at the old balance, and restart the clock
    ...
    bool _isTransfer =IERC20(_lp).transferFrom(msg.sender,address(this),count);
    require(_isTransfer,"lp transfer err");
    _balances_lp[msg.sender]+=count;
    _user_convertLPToDBW[msg.sender]=convertLPToDBW(_balances_lp[msg.sender]);   // the balance goes up
    ...
}
```

The claim then multiplies this new balance by the old time:

```solidity
function _staticIncome_(address useraddr_)internal virtual{
    uint256 count;
    uint256 countLP;
    (count,countLP) = staticIncome(useraddr_);        // balance now × (now − _staticsTime)
     _staticsTime[useraddr_]=block.timestamp;
     if(!_is_static_dynamic&&count+countLP>0&& !Address.isContract(useraddr_)){
        _transfer(address(this), useraddr_, count+countLP);
        ...
```

The same contract does it right in `transfer()`. Before it adds tokens to a recipient, it calls
`_staticIncome_(recipient)`. `pledge_lp()` doesn't.

---

## Root cause — why it was possible

**The balance changes, but the clock doesn't restart.** The new LP is paid for time before it was pledged.

The trace shows it for the first helper (the formula rounds part of the balance down to 1,688,000):

| | Value |
|---|---:|
| Pledged for the last two days | 0 |
| Value of the LP pledged just now | 1,688,967 DBW |
| Time since the clock started | 172,800 seconds (2 days) |
| Income by the formula | 25,619.04 DBW |
| Income really paid | 25,619.04 DBW ([output.txt:261](output.txt#L261)) |
| Correct income | **0** |

### Why use 18 helpers

One helper could be paid only once, because the claim restarts its clock. A new address has its own clock. The LP can
be taken back at once, so the same LP works for every helper. New addresses make the loss bigger, but they aren't the
bug. With a checkpoint in `pledge_lp()`, each of them would get 0.

---

## Preconditions

- The helper's clock must start some time before the pledge. The test moves time forward by two days for each helper
  ([output.txt:230](output.txt#L230)).
- The DBW contract must hold DBW to pay with.
- Enough money to create a large LP position for one transaction. Flash loans provide it.

`pledge_lp()` and the claim refuse contracts. They check whether the caller has code, and a contract has none while its
constructor runs. So each helper does everything in its constructor.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Amount | Trace |
|---|---|---:|---|
| 1 | Borrow USDT from four DODO pools and one PancakeSwap-style pair | 5,000,000 USDT | [output.txt:40](output.txt#L40) … |
| 2 | Swap 800,000 USDT to DBW and add liquidity | 2,110,988.90 LP | [output.txt:207](output.txt#L207) |
| 3 | Send all LP to helper 1 | 2,110,988.90 LP | [output.txt:211](output.txt#L211) |
| 4 | Helper 1 claims with nothing pledged; the clock starts | 0 DBW | [output.txt:224-227](output.txt#L224) |
| 5 | Two days pass | 172,800 s | [output.txt:230](output.txt#L230) |
| 6 | Helper 1 pledges all the LP | 2,110,988.90 LP | [output.txt:234](output.txt#L234) |
| 7 | Helper 1 claims at once | **25,619.04 DBW** | [output.txt:261](output.txt#L261) |
| 8 | Helper 1 takes the LP back and returns it. Its DBW goes to the pair | 2,110,988.90 LP | [output.txt:273](output.txt#L273) |
| 9 | The attacker adds USDT, so the DBW in the pair becomes new LP | — | — |
| 10 | Steps 3–9 with helpers 2–18; the LP grows each time | up to 32,848.87 DBW per helper | [output.txt:397](output.txt#L397) … [output.txt:2573](output.txt#L2573) |
| 11 | Remove the liquidity and sell the DBW for USDT | — | — |
| 12 | Repay all five loans | — | — |
| 13 | **Profit** | **21,699.52 USDT** | [output.txt:6](output.txt#L6) |

In total, **523,678.97 DBW** left the DBW contract.

---

## Diagrams

### Sequence of one helper (repeated 18 times)

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant H as New helper
    participant D as DBW contract

    A->>H: all the LP
    H->>D: getStaticIncome()
    Note over D: nothing pledged, pays 0<br/>the clock starts
    Note over H,D: two days pass
    H->>D: pledge_lp(2,110,989 LP)
    Note over D: balance: 0 to 1,688,967 DBW<br/>the clock is not restarted
    rect rgb(255,235,238)
    H->>D: getStaticIncome()
    Note over D: new balance × 2 days
    D-->>H: 25,619 DBW
    end
    H->>D: redemption_lp(2,110,989 LP)
    H-->>A: all the LP
    Note over A: next helper
```

### With and without the checkpoint

```mermaid
flowchart TD
    A["2 days passed, nothing pledged"] --> B["pledge_lp: add a large amount of LP"]
    B --> C{"pay for the past first<br/>and restart the clock?"}
    C -->|"deployed code: no"| D["claim = large balance × 2 days<br/>25,619 DBW"]
    C -->|"fixed code: yes"| E["past = 0 balance × 2 days = 0<br/>claim = large balance × 0 seconds = 0"]

    style D fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style E fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each magic number

- **18 helpers:** each new address gives one more payment for the same LP.
- **`2 * 24 * 60 * 60`:** two days on the clock. More time means more income. There is no lock on pledged LP.
- **`PairFlashLoanAmount` (3,037,214.23 USDT):** the amount borrowed from the PancakeSwap-style pair. Together with the
  four DODO loans it pays for the LP.
- **800,000 USDT:** buys the DBW that is needed next to the USDT to create LP.
- **USDT added after each helper:** turns the DBW reward in the pair into more LP, so the next reward is a little bigger.

---

## Remediation

1. **Pay for the past before you change the balance.** Call `_staticIncome_(msg.sender)` at the start of `pledge_lp()`.
   New LP then earns only from now on.
2. **Do it in every function that changes the balance.** Put the checkpoint in one internal function that all of them use.
   DBW did it in `transfer()` but forgot it in `pledge_lp()`.
3. **Don't rely on `isContract`.** It returns false while a constructor runs.
4. **Test it.** Wait, pledge, then claim in the same block. The income must be 0.

---

## Fix

**Settle pending static income before `pledge_lp()` raises the pledged LP.** `pledge_lp()` now
calls `_staticIncome_(msg.sender)` before it adds the new LP, as DBW's own `transfer()` /
`transferFrom()` already do for a recipient before crediting it. Nothing else changes: no storage
variable, no external function, no constructor.

```diff
     function pledge_lp (uint256 count) public{
         require(!Address.isContract(msg.sender),"the address is contract");
         require(count > 0,"count > 0");
+        // settle static income at the old LP balance, so the new LP only earns from now on
+        if(!hasRole(VIP_ROLE, msg.sender)){
+           _staticIncome_(msg.sender);
+        }
         uint256 _spend =IERC20(_lp).allowance(msg.sender,address(this));
         require(_spend>=count,"lp must be authorized first");
         uint256 _lpBalance =IERC20(_lp).balanceOf(msg.sender);
```

**Why it stops the exploit.** In the verified DBW implementation, static income is
`getAllBalance(user) × (now − _staticsTime[user]) × rate`: the balance at claim time, times all the
time since the user's last checkpoint. Each clone starts its clock (the PoC's warm-up
`getStaticIncome()`, then `vm.warp(+2 days)`), and only then pledges the whole LP position and
claims. The original `pledge_lp()` raised `_user_convertLPToDBW` without touching the clock, so LP
pledged 0 seconds earlier was paid for 2 days, 18 times over. With the fix, `pledge_lp()` first
settles the 2 days at the clone's old balance (zero, so nothing is paid) and restarts its clock;
the claim right after it sees 0 seconds and pays 0 DBW. The clone has no reward DBW to donate to
the pair, the attack's USDT top-up comes out as 0, and its first `Pair.mint()` reverts with
`Pancake: INSUFFICIENT_LIQUIDITY_MINTED`, unwinding the whole flash-loan transaction. On the
original code the same attack takes 523,678.97 DBW out of the dividend reserve and nets
21,699.51 USDT; on the patched code the reserve, the pair and the attacker's balance are unchanged.

**Provenance.** Beosin's analysis ([tweet](https://twitter.com/BeosinAlert/status/1639655134232969216),
quoted in the PoC header) names the cause: dividends are paid on the LP a user holds now, without
regard to what that position earned before. DBW published no fix: the proxy was later upgraded to
implementation `0x68e58d3b…bf53`, whose source is not verified on BscScan, so the code change here
is ours. It is the checkpoint-before-balance-change pattern DBW already uses for token transfers.
The implementation `0xb9EA86…5C629` is verified; its `DBW.sol` is what the Playground shows.
The payout is not keyed to a per-LP "already claimed" flag; it is `balance × time since the last
checkpoint`, which is why a checkpoint at pledge time removes it. Settling in `redemption_lp()`
too would be fairer to honest users who redeem between claims, but it is not needed to stop the
over-payment and is left out to keep the patch minimal.

**Verified with Foundry.** The patched source ([patch/src/DBW.sol](patch/src/DBW.sol)) is compiled
with the on-chain implementation's exact compiler settings (v0.8.17, bytecode match) and etched
over the DBW implementation behind the proxy at the fork block
([patch/runtime/](patch/runtime/0xb9ea86ca6ee0b2f4030c26ab54b6c5eb62d5c629.hex)).
[test/DBW_patch.sol](test/DBW_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2023-03-DBW_exp --match-path test/DBW_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsDividends` (control, original code) | PASS: attacker nets 21,699.51 USDT; 523,678.97 DBW leave the dividend reserve |
| `test_vulnerable_freshPledgeIsPaidForPastTime` (control, one clone step by an EOA) | PASS: LP pledged 0 s earlier is paid 1,168.80 DBW |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `Pancake: INSUFFICIENT_LIQUIDITY_MINTED`; attacker 0 USDT, reserve and pair balances unchanged |
| `test_patched_freshPledgeEarnsNothingYet` (same clone step, patched code) | PASS: 0 DBW paid for 0 s of pledging |
| `test_patched_pledgeEarnsOverTimeAndRedeems` (honest staking) | PASS: 10 days of pledging pay 5,843.98 DBW; the LP is redeemed in full |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `pledge_lp()`. "Go to the fix" jumps to the new settle call, where
the first clone's 2-day-old checkpoint is settled at a zero balance before any LP is added.

---

## How to reproduce

The PoC lives in a standalone Foundry project:

```bash
_shared/run_poc.sh 2023-03-DBW_exp --mt testExploit -vvvvv
```

- RPC: a **BSC archive** endpoint is required for the fork at block **26,745,691**. `foundry.toml` uses `https://bsc-mainnet.public.blastapi.io`; pruned BSC RPCs fail with `header not found` / `missing trie node`.
- Result: `[PASS] testExploit()`.

Expected tail (copied from [output.txt](output.txt)):

```
[PASS] testExploit() (gas: 36945445)
Logs:
  Attacker USDT balance after exploit: 21699.523733005334387364
Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*Reference: SlowMist Hacked — https://hacked.slowmist.io/ (DBW, BSC, ~$21.7K). Beosin: https://twitter.com/BeosinAlert/status/1639655134232969216.*
