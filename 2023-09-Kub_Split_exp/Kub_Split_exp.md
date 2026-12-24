# Split (Kub) Exploit — A Token Split Didn't Reach the Pool, So It Ran 35 Times in One Transaction

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/incorrect-order-of-operations · vuln/oracle/spot-price

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many unrelated
> PoCs that do not whole-compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable sources: [Split.sol](sources/Split_c98E18/Split.sol),
> [StakingRewards.sol](sources/StakingRewards_3A006d/StakingRewards.sol).

---

## Key info

| | |
|---|---|
| **Loss** | About $38,000: the attacker kept **22,049.48 BUSDT + 126.38 KUB** after repaying all flash loans (the KUB was worth about $16,000 at the pool price) |
| **Vulnerable contract** | `Split` token — [`0xc98E183D2e975F0567115CB13AF893F0E3c0d0bD`](https://bscscan.com/address/0xc98E183D2e975F0567115CB13AF893F0E3c0d0bD#code) |
| **Co-conspiring contract** | `StakingRewards` — [`0x3A006dD44a4a0e43C942f57d452a6a7Ada25AdC3`](https://bscscan.com/address/0x3A006dD44a4a0e43C942f57d452a6a7Ada25AdC3#code) and [`0x26Eea9ff…`](https://bscscan.com/address/0x26Eea9ff2f3caDec4d6Fc4f462F677b58AB31Ab0#code) |
| **Victim pools** | BUSDT/Split `0xe4D038…155fF`, KUB/Split `0x16bF07…C570`, BUSDT/KUB `0x39aDFE…7600` & `0x1E338D…11AF` |
| **Attacker EOA** | [`0x7Ccf451D3c48C8bb747f42F29A0CdE4209FF863e`](https://bscscan.com/address/0x7Ccf451D3c48C8bb747f42F29A0CdE4209FF863e) |
| **Attack contract** | [`0xa7fe9c5d4b87b0d03e9bb99f4b4e76785de26b5d`](https://bscscan.com/address/0xa7fe9c5d4b87b0d03e9bb99f4b4e76785de26b5d) |
| **Attack tx** | [`0x2b0877b5495065e90d956e44ffde6aaee5e0fcf99dd3c86f5ff53e33774ea52d`](https://bscscan.com/tx/0x2b0877b5495065e90d956e44ffde6aaee5e0fcf99dd3c86f5ff53e33774ea52d) |
| **Chain / block / date** | BSC / fork at 32,021,099 (`32_021_100 - 1`) / ~Sep 22 2023 |
| **Compiler** | Solidity `v0.8.4+commit.c7e474f2`, optimizer enabled (1 / 200 runs) |
| **Bug class** | `setSplit()` doubles the supply but not the balance of the pool that it reads its price from, so the price doesn't fall and the split repeats on every transfer |

---

## TL;DR

`Split` is a token that splits, like a stock: when its price is above **100 USDT**, everyone's balance should double and the price should fall
by half. This is harmless if it happens to all holders at the same time, because everyone keeps the same share.

The code did it in two parts. The total supply doubles at once. Each balance doubles only **when that account is next part of a transfer**. The
important mistake: the pool that the price comes from was also not updated. So after a split, the price was **still above 100 USDT**, and
the next transfer started another split.

1. The attacker borrows 1.87 million BUSDT and buys a little KUB. They give 10.05 KUB to the KUB/Split pool. The Split price is now about
   101.4 USDT.
2. They buy 13.76 Split. Then they send 0 tokens to themselves, 30 times. Each transfer starts a new split. Altogether there are **35
   splits**, and the pool's reserve stays at 901.16 Split each time ([output.txt:246](output.txt), [:1448](output.txt)).
3. They touch the BUSDT/Split pool with a transfer of 0. Its 27.55 Split become **59 billion** in one step. The pool's own record still says
   27.55, so `skim()` gives the difference to the attacker ([output.txt:1497](output.txt)). The KUB/Split pool gives
   another 15 trillion ([:1572](output.txt)).
4. They sell these Split tokens for KUB and the KUB for BUSDT to two staking contracts, repay the loans and keep
   **22,049.48 BUSDT and 126.38 KUB**.

---

## Background — what the contracts do

`Split` has two counters for its splits:

- `split`: how many splits have happened in total.
- `spr[account]`: how many of them this account has already received.

If an account is behind, the next transfer from or to it doubles its balance once for each missing split. This saves gas, because the contract doesn't have to visit
all holders.

The price comes from the KUB/Split pool (`fistLP` in the code): KUB in the pool × KUB price ÷ Split in the pool.

The project also has two `StakingRewards` contracts. Their `sell()` function buys Split or KUB from anyone. If they don't have enough KUB or
BUSDT, they take it out of the liquidity that they own in the pools.

| At the start of the attack | |
|---|---|
| KUB/Split pool | 720.42 KUB and 901.16 Split ([output.txt:246](output.txt)) |
| BUSDT/Split pool after the attacker's purchase | 12,530.97 BUSDT and 27.55 Split ([output.txt:309](output.txt)) |
| Flash loans | 1,874,170 BUSDT from five DODO pools ([output.txt:143-185](output.txt)) |

---

## The vulnerable code

### 1. The split forgets the pool

```solidity
function setSplit() public {
    if(getTokenPrice() > 100 ether){
        split++;
        _total(split);        // the total supply doubles
        IFactory(LP).sync();  // ⚠️ the pool records its balance, but nobody has doubled this balance
    }
}
```
([Split.sol:1231-1237](sources/Split_c98E18/Split.sol#L1231-L1237))

`sync()` was probably meant to tell the pool about the new balance. But `_balance(LP, split)` never runs before it, so
the pool records the same number again.

### 2. The price reads the same, unchanged balance

```solidity
uint kubUSDT = KUB.balanceOf(fistLP) * kubPrice / 1 ether;
uint fistlpToken = kubUSDT * 1 ether / IERC20(address(this)).balanceOf(fistLP);   // ⚠️ still 901.16 Split
```
([Split.sol:1238-1246](sources/Split_c98E18/Split.sol#L1238-L1246), shortened)

### 3. Every transfer can start a split

```solidity
function _beforeTokenTransfer(address from,address to,uint amount) internal override trading{
    if(LP != address(0) && from !=LP){
       setSplit();             // runs even for a transfer of 0 tokens to yourself
    }
    _balance(from,split);      // doubles the balance once for each missing split
    _balance(to,split);
```
([Split.sol:1164-1169](sources/Split_c98E18/Split.sol#L1164-L1169))

---

## Root cause — why it was possible

A split is a loop with a built-in brake: the price rises above the limit → split → the price falls by half → stop. `setSplit()` checks the price,
but the split doesn't change that price. **The brake is missing.**

| | Correct split | What happened |
|---|---|---|
| Total supply | × 2 | × 2 |
| Split in the KUB/Split pool | 901.16 → 1,802.31 | 901.16 → **901.16** |
| Price after the split | about 50.7 USDT | still about **101.4 USDT** |
| Next transfer | nothing happens | **splits again** |

So the attacker decided how often the token splits: once for each transfer. That alone would still be fair if everyone received all splits. But an
exchange pool keeps its **own record** of its balance. When the pool is touched, its balance jumps up and its record stays the same. `skim()` pays out
the difference to the caller. In this way the attacker received the new tokens of the pools as well.

**What only helped:**

- The spot price. The attacker needed it to be a little above 100 USDT and paid about 10 KUB for this. A price that is harder to move makes the start more
  difficult. But after any honest rise above 100 USDT, the same loop would run.
- `setPair()` is open to everyone, and the attacker called it. It only marks a pool for trading fees. No price is read from the new
  fakeUSDC/Split pool. The attacker used that pool as a detour to sell 55.10 Split for 8,261.70 BUSDT ([output.txt:1841](output.txt)).
- `balanceOf()` shows 1 wei for empty accounts. The doubling uses the real stored balance, and 2 × 0 is still 0.

---

## Preconditions

- The Split price is near 100 USDT. The attacker pushed it over the limit with 10.05 KUB.
- Transfers of 0 tokens are allowed, as in most tokens. They make each extra split almost free.
- There is a buyer for the new tokens. The pools and the `sell()` functions of the staking contracts were the buyers.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Trace | Result |
|---|---|---|---|
| 1 | Take five flash loans | [:143-185](output.txt) | 1,874,170 BUSDT |
| 2 | Buy 10.05 KUB for 4,102.28 BUSDT and give it to the KUB/Split pool | [:203-246](output.txt) | Price about 101.4 USDT |
| 3 | Buy 13.76 Split for 8,353.98 BUSDT | [:254-310](output.txt) | This transfer starts the first split |
| 4 | Send 0 Split to themselves, 30 times | [:444-1449](output.txt) | A new split each time; the pool stays at 901.16 |
| 5 | Touch the BUSDT/Split pool, then `skim()` | [:1450-1498](output.txt) | 59.17 billion Split |
| 6 | Touch the KUB/Split pool, then `skim()` | [:1519-1572](output.txt) | 15.48 trillion Split |
| 7 | Touch it again and `sync()` | [:1587-1627](output.txt) | The reserve is now 1,802.31; the price falls and the splits end |
| 8 | `skim()` the BUSDT/Split pool two more times | [:1631-1688](output.txt) | 59.17 and 177.50 billion Split |
| 9 | Sell 55.10 Split through the fakeUSDC pool | [:1720-1851](output.txt) | 8,261.70 BUSDT |
| 10 | `sell()` Split for KUB, 100 times | from [:1882](output.txt) | KUB from the liquidity of the staking contract |
| 11 | `sell()` KUB for BUSDT, 10 times | until [:16628](output.txt) | BUSDT from the BUSDT/KUB pool |
| 12 | Repay the loans | [:16635-16705](output.txt) | |

---

## Profit / loss accounting (net of flash loans)

| Asset | Before | After |
|---|---:|---:|
| BUSDT | 0 | **22,049.48** |
| KUB | 0 | **126.38** |
| Split | 0 | 31.65 trillion (worthless after the attack) |

The money came from the liquidity that the staking contracts owned in the KUB/Split and BUSDT/KUB pools.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant S as Split token
    participant K as KUB/Split pool (price)
    participant B as BUSDT/Split pool
    participant R as Staking contracts

    A->>K: give 10.05 KUB, sync()
    Note over K: price 101.4 USDT
    A->>S: buy 13.76 Split
    loop 30 times
        A->>S: transfer(self, 0)
        S->>K: read the price: still 101.4
        S->>S: split again, supply x2
        S->>K: sync(): still 901.16 Split
    end
    A->>S: transfer(BUSDT/Split pool, 0)
    S->>B: balance 27.55 becomes 59 billion
    A->>B: skim()
    B-->>A: 59 billion Split
    A->>K: the same: skim()
    K-->>A: 15 trillion Split
    A->>R: sell() Split for KUB, KUB for BUSDT
    R-->>A: KUB and BUSDT
```

### The missing brake

```mermaid
flowchart TD
    T["Any transfer, even of 0 tokens"] --> P{"Price above 100 USDT?"}
    P -- no --> N(["No split"])
    P -- yes --> S["Supply x2"]
    S --> Y["sync() the price pool"]
    Y --> Q{"Was the pool's balance doubled first?"}
    Q -- "yes (the fix)" --> H["Price falls by half"]
    H --> N
    Q -- "no (the bug)" --> L["Price stays above 100 USDT"]
    L -- "next transfer" --> T

    style L fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style H fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Apply the split to the pool before `sync()`.** This is the fix below. The price then falls, and the split stops by itself.
2. **Allow only one split per day**, for example, or let only the team start it. Then an error like this can't repeat within one transaction.
3. **Update every pool together with the split.** A pool that is updated later has a surplus that anyone can take with `skim()`.
4. **Don't start important actions from a spot price.** Use an average price over a longer time.
5. **Don't let a contract sell its liquidity at the spot price to anyone**, as `StakingRewards.sell()` does
   ([StakingRewards.sol:767-788](sources/StakingRewards_3A006d/StakingRewards.sol#L767-L788)).

---

## Fix

**Apply a split to the price pool before syncing it, so one price reading cannot split twice.**
When `setSplit()` performs a split it now applies it to `LP` (the pool it syncs) and to `fistLP`
(the pool `getTokenPrice()` reads; here both are the KUB/Split pair) before calling `sync()`. Two
lines are added; the storage layout, the interface, the 100-USDT trigger and the doubling routines
are unchanged.

```diff
         if(getTokenPrice() > 100 ether){
             split++;
             _total(split);
+            _balance(LP,split);     // FIX: apply the split to the pool before sync(), so its reserves double
+            _balance(fistLP,split); // FIX: and to the price pool, so getTokenPrice() halves and the split cannot repeat
             IFactory(LP).sync();
         }
     }
```

**Why it stops the exploit.** A split doubles `_totalSupply` at once but each account's balance
only when that account is next touched by a transfer. `setSplit()` synced the KUB/Split pool
without touching it, so the pool's Split balance, its reserve and the price read from it all stayed
where they were. Once the attacker had pushed the price just over 100 USDT (720.42 KUB at
126.84 USDT against 901.16 Split, about 101.4), every transfer, including `transfer(self, 0)`,
split again: the original run performs 35 splits in one transaction, which is what doubles the
attacker's and the pairs' balances again and again and makes `skim()` pay out. With the fix the
first split doubles the pool's Split to 1,802.31, the price halves to about 50.7, and no further
split happens. The 30 zero-value transfers then double nothing, the skims return nothing, and the
attack reverts with `ERC20: transfer amount exceeds balance` when it tries to fund its
fakeUSDC/Split pair with Split it does not have. No BUSDT or KUB leaves the pools.

**Provenance.** No post-mortem, fix commit or fixed redeploy of `Split` was found; the
[CertiK alert](https://twitter.com/CertiKAlert/status/1705966214319612092) says only "pool
manipulation using a fake USDC token". The fix is ours, derived from the trace: it makes the
`sync()` that `setSplit()` already calls publish the split, so a price reading above the threshold
buys at most one split per doubling of the price. It is not a full redesign: the trigger is still a
spot price (item 4 of the Remediation above) and a split still doubles the balances of other,
un-synced pairs.

**Verified with Foundry.** `Split` is verified on BscScan, but this page's Playground has no source
view for it, so the patch is checked in Foundry only. [build-runtime.py](patch/build-runtime.py)
checks that the verified source recompiles (solc 0.8.4, optimizer 200 runs) to the deployed runtime
apart from the metadata hash, then compiles the patched [Split.sol](patch/src/Split.sol) into
`patch/runtime/`; [Kub_Split_patch.sol](test/Kub_Split_patch.sol) etches it over the token and runs
the Playground's copy of the attack (`KubSplitExploit`). `anvil_state.json` holds a one-byte code at
the address of the fakeUSDC/Split pair the attack creates, which makes `createPair` collide (the
original `testExploit()` fails offline for that reason); the patch test clears it in `setUp()`.

```bash
python3 patch/build-runtime.py                                                  # from the PoC folder
_shared/run_poc.sh 2023-09-Kub_Split_exp --match-path test/Kub_Split_patch.sol -vv   # from the registry root
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitProfits` (control, original code) | PASS: 35 splits; attacker ends with 22,049.483174547645804689 BUSDT and 126.379336484940877783 KUB |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `ERC20: transfer amount exceeds balance`; attacker 0 BUSDT, 0 KUB; BUSDT/Split keeps 4,176.99 BUSDT, KUB/Split keeps 710.37 KUB; supply and split count unchanged |
| `test_patched_splitHappensOnceAndTransfersWork` (functionality) | PASS: a buyer gets 3.8623 Split for 1,000 BUSDT; after the pool's price passes 100 USDT the next transfer splits once (supply ×2, pool reserve 901.16 → 1,802.31 Split, receiver gets the exact amount) and the following transfer does not split |
| `test_vulnerable_splitRepeatsOnEveryTransfer` (control) | PASS: the same two transfers on the original code split twice; the pool reserve stays at 901.16 |

The Playground on this page has no Patched mode: its bundle has no source view for `Split`, so there
is nothing to patch in the Source pane.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo
does not whole-compile under a single `forge build`):

```bash
_shared/run_poc.sh 2023-09-Kub_Split_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 32,021,099). `foundry.toml`
  uses `https://bsc-mainnet.public.blastapi.io`, which serves historical state at that
  block; most public BSC RPCs prune it and fail with `header not found` /
  `missing trie node`.
- Result: `[PASS] testExploit()`.

Expected tail (from [output.txt](output.txt)):

```
  Attacker BUSDT balance after attack: 22049.483174547645804689
  Attacker KUB balance after attack:   126.379336484940877783
  Attacker Split balance after attack: 31651945174745.793911796322504040
Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 49.12s
```

---

*References: CertiK Alert — https://twitter.com/CertiKAlert/status/1705966214319612092
(Split / Kub, BSC, ~$22K). SlowMist Hacked archive — https://hacked.slowmist.io/.*
