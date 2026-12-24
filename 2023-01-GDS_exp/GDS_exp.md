# GDS Coin Exploit — LP Mining Pays 100 Accounts for the Same LP Tokens

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/defi/reward-accounting

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). The fork is served **offline** from the bundled
> `anvil_state.json` (the test calls `createSelectFork("http://127.0.0.1:8546", 24_449_918)`,
> a local Anvil port — no public RPC is required).
> Full verbose trace: [output.txt](output.txt) (16,358 lines).
> Verified vulnerable source:
> [sources/GDSToken_C1Bb12/GDSToken.sol](sources/GDSToken_C1Bb12/GDSToken.sol)
> (the bundled file is a single JSON of concatenated sources; the GDSToken contract lives in
> its `GDS.sol` entry).

---

## Key info

| | |
|---|---|
| **Loss** | **~207,248.32 USDT** net profit to the attacker (≈ $207K at the time). Raw-wei figure logged by the PoC: `207248323853403323395141` USDT [output.txt:16249](output.txt). The two real-world attack transactions drained multiple GDS pools; this PoC reproduces the profit mechanism on the forked state. |
| **Vulnerable contract** | `GDSToken` ([`0xC1Bb12560468fb255A8e8431BDF883CC4cB3d278`](https://bscscan.com/address/0xC1Bb12560468fb255A8e8431BDF883CC4cB3d278#code)), function `_settlementLpMining` |
| **Victim pool** | GDS/USDT PancakeSwap pair [`0x4526C263571eb57110D161b41df8FD073Df3C44A`](https://bscscan.com/address/0x4526C263571eb57110D161b41df8FD073Df3C44A), which lost its USDT, and the GDS mining pool `0xDd3e33…B650`, which paid the rewards |
| **Attacker EOA / contract** | PoC attack contract `ContractTest` = [`0x7FA9385bE102ac3EAc297483Dd6233D62b3e1496`](https://bscscan.com/address/0x7FA9385bE102ac3EAc297483Dd6233D62b3e1496) (the test deploys its own `ClaimReward` helper clones; on-chain the same pattern was run from an EOA-funded contract) |
| **Attack tx (reference)** | [`0xf9b6cc083f6e0e41ce5e5dd65b294abf577ef47c7056d86315e5e53aa662251e`](https://bscscan.com/tx/0xf9b6cc083f6e0e41ce5e5dd65b294abf577ef47c7056d86315e5e53aa662251e) and [`0x2bb704e0d158594f7373ec6e53dc9da6c6639f269207da8dab883fc3b5bf6694`](https://bscscan.com/tx/0x2bb704e0d158594f7373ec6e53dc9da6c6639f269207da8dab883fc3b5bf6694) |
| **Chain / block / date** | BSC (chainId 56) / forked at block **24,449,918** [output.txt:12](output.txt) / Jan 2023 |
| **Compiler / optimizer** | GDSToken: Solidity **v0.8.0+commit.c7dfd78e**, optimizer **enabled (1)**, **200 runs**, not a proxy (`_meta.json`). PoC compiled with `evm_version = "cancun"` (`foundry.toml`) |
| **Flash-loan sources** | `SwapFlashLoan` (Saddle-style) [`0x28ec0B36F0819ecB5005cAB836F4ED5a2eCa4D13`] + DODO DVM pool [`0x26d0c625e5F5D6de034495fbDe1F6e9377185618`] |
| **Bug class** | Reward calculation: LP mining pays on the LP balance at the moment of payment, not on LP held during the period |

---

## TL;DR

GDS paid daily rewards to people who held its LP tokens. To calculate a reward, it only looked at how many LP tokens the account held at that moment. The attacker prepared 100 accounts, borrowed money to get a huge amount of LP, and passed the same LP tokens from one account to the next. Each account was paid as if it had held them all day.

1. The attacker creates **100 helper contracts**. Each one holds a tiny amount of LP (36.73) for a moment and sends some
   GDS away. This starts its reward clock ([output.txt:281-296](output.txt)).
2. A new reward day starts.
3. The attacker borrows **2,378,713 USDT** and turns part of it into **2,115,206 LP**, 63% of all LP tokens
   ([output.txt:6848](output.txt), [output.txt:6861](output.txt), [output.txt:6994](output.txt)).
4. They send all the LP to helper 1. It triggers its reward and is paid **194,990 GDS**
   ([output.txt:7010](output.txt)). It sends the LP back. Helper 2 gets the same LP and the same reward, and so on, 100
   times.
5. The helpers are paid **19,498,992 GDS** in total. The attacker sells it, repays the loans and keeps
   **207,248 USDT** ([output.txt:16249](output.txt)).

---

## Background — what GDS Coin does

GDS is a token on BNB Chain with several reward programs. One is **LP mining**: people who provide liquidity to the
GDS/USDT pair get a share of new GDS every day. A day is 28,800 blocks and is called an **epoch**.

The rewards come from a wallet that held 42 million GDS at launch. There is no staking. The token reads the user's LP
balance directly from the pair and pays when the user sends GDS to the pair or to the burn address.

| Item | Value | Source |
|---|---:|---|
| Epoch length | 28,800 blocks | `theDayBlockCount` |
| Pair before the attack | 290,370 USDT / 5,573,538 GDS | [output.txt:81](output.txt) |
| Total LP when helper 1 is paid | 3,351,836 | [output.txt:7007](output.txt) |
| LP that the attacker holds | 2,115,206 (63.1%) | [output.txt:7005](output.txt) |

---

## The vulnerable code

```solidity
function _settlementLpMining(address _from)internal {
    uint256 _lpTokenBalance = IERC20(gdsUsdtPair).balanceOf(_from);     // ⚠️ the balance right now
    uint256 _lpTokenTotalSupply = IERC20(gdsUsdtPair).totalSupply();
    if(lastEpoch[_from] >0 && currentEpoch > lastEpoch[_from] && _lpTokenBalance>0){
       uint256 _totalRewardAmount= 0;
       for (uint i = lastEpoch[_from]; i < currentEpoch; i++) {
          _totalRewardAmount += everyEpochLpReward[i];
          _totalRewardAmount += everyDayLpMiningAmount;
       }

       uint256 _lpRewardAmount =  _totalRewardAmount*_lpTokenBalance/_lpTokenTotalSupply;
       _internalTransfer(lpPoolContract,_from,_lpRewardAmount,4);       // paid for the whole epoch

       lastEpoch[_from] = currentEpoch;
    }

    if(lastEpoch[_from] == 0 && _lpTokenBalance >0){
        lastEpoch[_from] = currentEpoch;                                // the clock starts here
    }
    ...
}
```
([GDSToken.sol](sources/GDSToken_C1Bb12/GDSToken.sol), `_settlementLpMining`)

Two facts matter:

- **The reward uses the LP balance at the moment of payment.** It doesn't matter how much LP the account held during the
  epoch, or for how long.
- **Nothing remembers which LP tokens were already paid.** The token saves the last paid epoch per account, not per LP
  token.

---

## Root cause — why it was possible

**The reward is "LP now × time since the last payment".** The two parts don't belong together. The time covers a whole
epoch. The LP balance can be one second old.

So the attacker needs only a little LP at the start of the epoch and a lot at the end. And because LP tokens can be sent
to anyone, the same tokens can be counted for many accounts.

The numbers show it. Helper 1 held 36.73 LP when its clock started. It was paid for 2,115,206 LP. One helper gets 63.1%
of the epoch's reward. A hundred helpers together get **6,310%** of it.

### What is not the cause

`pureUsdtToToken()` reads the current pair price, which is a weak point. But here it only decides how much GDS each
helper burns at the start: 1,762 GDS ([output.txt:281](output.txt)). That is a cost for the attacker, not a gain. The fix
doesn't touch this function.

The 600,000 USDT swap isn't a price attack either. The attacker needs both USDT and GDS to create LP tokens.

---

## Preconditions

- LP mining is switched on.
- A new epoch starts between the preparation and the payment. The test moves forward 1,100 blocks
  ([output.txt:6844](output.txt)).
- Enough money to hold most of the LP for one transaction. Two flash loans provide it.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Amount | Trace |
|---|---|---:|---|
| 1 | Swap 50 WBNB to USDT | 12,277.60 USDT | [output.txt:47](output.txt) |
| 2 | Create a small LP position | 36.73 LP | [output.txt:174](output.txt) |
| 3 | Helper 1 holds the 36.73 LP and burns GDS; its clock starts at epoch 29 | 1,762.17 GDS burned | [output.txt:281-296](output.txt) |
| 4 | The same for helpers 2–100, with the same LP | — | — |
| 5 | Move forward 1,100 blocks | — | [output.txt:6844](output.txt) |
| 6 | Flash loan from the Swap pool | 2,063,196.66 USDT | [output.txt:6848](output.txt) |
| 7 | Flash loan from DODO | 315,517.01 USDT | [output.txt:6861](output.txt) |
| 8 | Swap 600,000 USDT to GDS, then add liquidity | attacker holds 2,115,205.92 LP | [output.txt:6874](output.txt), [output.txt:6994](output.txt) |
| 9 | Send all LP to helper 1; it triggers the payment for epoch 29 | **194,989.92 GDS** | [output.txt:6995-7010](output.txt) |
| 10 | Helper 1 returns the LP and sells its GDS | — | [output.txt:7025](output.txt) |
| 11 | Steps 9–10 for helpers 2–100, each paid the same amount | **19,498,991.74 GDS in total** | [output.txt:7101](output.txt) … [output.txt:16019](output.txt) |
| 12 | Remove the liquidity and sell the remaining GDS | 119,695.75 USDT from the last sale | [output.txt:16100](output.txt), [output.txt:16204](output.txt) |
| 13 | Repay DODO | 315,517.01 USDT | [output.txt:16213](output.txt) |
| 14 | Repay the Swap pool with its fee | 2,064,848.54 USDT | [output.txt:16230](output.txt) |
| 15 | **Final balance** | **219,748.32 USDT** | [output.txt:16246](output.txt) |

### Profit / loss accounting

| Item | USDT |
|---|---:|
| Final balance | 219,748.32 |
| Cost of the 50 WBNB, counted by the test as 50 × 250 | −12,500.00 |
| **Profit** | **207,248.32** |

The money came from the pair. Its USDT fell from 290,370 to 81,248, because the attacker sold GDS that had cost almost
nothing.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant H as 100 helpers
    participant G as GDS token
    participant P as GDS/USDT pair

    A->>H: lend 36.73 LP to each, one after another
    H->>G: burn some GDS
    Note over G: reward clock starts<br/>epoch 29
    Note over G: a new epoch starts
    A->>P: borrow USDT, create 2,115,206 LP
    rect rgb(255,235,238)
    loop for each of the 100 helpers
        A->>H: send all 2,115,206 LP
        H->>G: send 10,000 wei of GDS
        G->>P: how much LP does this helper hold?
        P-->>G: 2,115,206
        G-->>H: 194,990 GDS
        H-->>A: return all the LP
    end
    end
    H->>P: sell the GDS for USDT
    A->>A: repay the loans, keep 207,248 USDT
```

### The same LP tokens, paid 100 times

```mermaid
flowchart LR
    LP["the same<br/>2,115,206 LP"] --> H1["helper 1<br/>194,990 GDS"]
    LP --> H2["helper 2<br/>194,990 GDS"]
    LP --> H3["…"]
    LP --> H100["helper 100<br/>194,990 GDS"]
    H1 --> T(["19,498,992 GDS<br/>63 times the whole epoch's reward"])
    H2 --> T
    H3 --> T
    H100 --> T

    style LP fill:#fff3e0,stroke:#ef6c00,stroke-width:2px
    style T fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Why each magic number

| Value | Why |
|---|---|
| `50 ether` | Pays for the GDS that the helpers burn and the first small LP position. |
| `100` helpers | Each helper is one more payment for the same LP. |
| `pureUsdtToToken(100 * 1e18)` | The GDS that each helper burns at the start, worth about 100 USDT. |
| `block.number + 1100` | Enough blocks for the next epoch to start. |
| `600_000 * 1e18` | Buys the GDS that is needed next to the USDT to create LP tokens. |
| `10_000` in `withdraw()` | A tiny GDS transfer to the burn address. It only triggers the payment. |
| `* 10_000 / 9_992 + 1000` | The loan amount plus the Swap pool's 0.08% fee. |

---

## Remediation

1. **Pay only for LP that was locked in the contract.** Users stake LP, and the contract keeps its own record of who
   staked how much. The same tokens can't be staked by two accounts.
2. **Settle before the balance changes.** When the staked amount goes up, first pay for the past at the old amount. Then
   new LP earns only from now on.
3. **Don't use `balanceOf` for rewards.** A balance can be borrowed or moved in the same transaction.
4. **Check the total.** The sum of all payments for an epoch must not exceed the reward for that epoch. This check alone
   would have stopped the attack after the second helper.

---

## Fix

**Pay LP mining on LP staked in the token, not on the wallet balance read at settlement.**
`_settlementLpMining()` sizes the reward by a new `stakedLp[_from]` instead of
`IERC20(gdsUsdtPair).balanceOf(_from)`. LP enters and leaves that balance only through two new
functions, `stakeLp()` and `unstakeLp()`, which escrow the LP in the token contract and settle
before and after the change. The new mapping is appended after the last state variable, so the
storage layout is unchanged. Nothing else changes.

```diff
     address private _admin;
-    
+    mapping(address => uint256) public stakedLp;
 
     function _settlementLpMining(address _from)internal {
-        uint256 _lpTokenBalance = IERC20(gdsUsdtPair).balanceOf(_from);
+        uint256 _lpTokenBalance = stakedLp[_from];
         uint256 _lpTokenTotalSupply = IERC20(gdsUsdtPair).totalSupply();
 
+    // LP mining pays on LP staked in this contract, not on the pair balance read at
+    // settlement: staked LP cannot be flash-loaned in for one call, nor counted for
+    // several accounts at once.
+    function stakeLp(uint256 _amount) public virtual returns(bool){
+        _refreshEpoch();
+        if(isOpenLpMining){
+            _settlementLpMining(msg.sender);
+        }
+        require(IERC20(gdsUsdtPair).transferFrom(msg.sender,address(this),_amount),"stake error");
+        stakedLp[msg.sender] += _amount;
+        if(isOpenLpMining){
+            _settlementLpMining(msg.sender);
+        }
+        return true;
+    }
+
+    function unstakeLp(uint256 _amount) public virtual returns(bool){
+        _refreshEpoch();
+        if(isOpenLpMining){
+            _settlementLpMining(msg.sender);
+        }
+        stakedLp[msg.sender] -= _amount;
+        if(stakedLp[msg.sender] == 0){
+            lastEpoch[msg.sender] = 0;
+        }
+        require(IERC20(gdsUsdtPair).transfer(msg.sender,_amount),"unstake error");
+        return true;
+    }
```

**Why it stops the exploit.** The profit comes from LP mining, not from the swaps. Every
`ClaimReward` clone is registered for LP mining while it briefly holds the attacker's LP
(`transferToken()`), and after the epoch rolls over each clone's `withdraw()` settles while it
holds the whole LP position, including the LP minted from flash-loaned USDT. The original
settlement read that balance, so all 100 clones were paid for the same LP: 18,952,809.94 GDS left
`lpPoolContract` in the control run (the first clone alone received 194,989.92 GDS in [output.txt](output.txt)). With
the fix the clones have staked nothing, so they earn nothing. Without that GDS to sell, the
attacker cannot repay the Saddle flash loan and the transaction reverts with
`BEP20: transfer amount exceeds balance`.

**Provenance.** Derived. No post-incident GDS code fix was found, and the PeckShield/BlockSec alerts
cited below could not be retrieved (X requires a login). The root cause is taken from the verified
source and the trace: the `Reward` events with type 4 (LP mining) emitted inside each clone's
`withdraw()` carry the payout. The spot price in
`pureUsdtToToken()` only sets how much GDS each clone burns to `dead` during registration, and the
fix does not need to touch it. Escrowing the LP (the MasterChef pattern) is
the standard way to make a reward follow LP that cannot be moved between accounts or borrowed for
one call. LP that a holder already had in the wallet earns nothing until it is staked.

**Verified with Foundry.** The patched source ([patch/src/GDS.sol](patch/src/GDS.sol)) is compiled
with the on-chain contract's exact compiler settings, immutables carried over, and etched over the
live `GDSToken` at the fork block
([patch/runtime/](patch/runtime/0xc1bb12560468fb255a8e8431bdf883cc4cb3d278.hex)).
[test/GDS_patch.sol](test/GDS_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2023-01-GDS_exp --match-path test/GDS_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_lpMiningDrainsUsdt` (control, original code) | PASS: attacker ends with 219,748.32 USDT from a 50 BNB seed; 18,952,809.94 GDS of LP mining paid; pair USDT 290,370.25 → 81,247.65 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the flash-loan leg reverts with `BEP20: transfer amount exceeds balance`; attacker USDT 0, pair USDT (302,647.86) and the LP reward pool unchanged |
| `test_patched_stakedLpEarnsMining` (LP mining still works) | PASS: 34,450.18 staked LP earns 8,280.31 GDS, exactly its pro-rata share of the elapsed epochs; LP only held in a wallet earns nothing; `unstakeLp` returns the LP |

The PoC's own `testExploit` fails on the offline fork with a `CreateCollision` (the state already
has code at one of the test contract's CREATE addresses), with or without the patch; the control
test above deploys the same attack with CREATE2.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `GDSToken`. "Go to the fix" stops at the first clone's `withdraw()`
settlement, where `stakedLp` is 0 and no reward is paid.

---

## How to reproduce

The PoC runs fully offline against the bundled `anvil_state.json`. The shared harness boots a local
Anvil on `127.0.0.1:8546` serving that state, and `setUp()` forks it at block `24,449,918`.

```bash
# from the evm-hack-registry repo root
_shared/run_poc.sh 2023-01-GDS_exp --mt testExploit -vvvvv
```

Notes:
- The test name is `testExploit` ([test/GDS_exp.sol:81](test/GDS_exp.sol#L81)) — pass it via `--mt`.
- `foundry.toml` uses `evm_version = "cancun"` and only sets `fs_permissions` (read) and
  `eth_rpc_retries`; the actual RPC is the local Anvil, not a public endpoint.
- The run is long (~7 min: the trace reports `finished in 430.38s`) because 100 clones each execute a
  full reward + swap cycle.

Expected tail of `output.txt` (verbatim):

```
Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 430.38s (429.75s CPU time)

Ran 1 test suite in 431.08s (430.38s CPU time): 1 tests passed, 0 failed, 0 skipped (1 total tests)
```

with the single log line:

```
Attacker USDT balance after exploit: 207248.323853403323395141
```

*Reference: PeckShield alert — https://twitter.com/peckshield/status/1610095490368180224 ; BlockSec analysis — https://twitter.com/BlockSecTeam/status/1610167174978760704*
