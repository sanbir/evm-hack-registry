# ZABU Finance Exploit — MasterChef Reward Inflation via Fee-on-Transfer `lpSupply` Collapse

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/oracle/price-manipulation

> One-line: ZABU Finance's MasterChef farm computes rewards-per-share from its **live** SPORE balance, and SPORE is a 6%-fee deflationary token — so an attacker repeatedly deposit/withdraws to bleed the farm's SPORE balance down to **3 wei**, making `accRewardPerShare` explode and letting a tiny legitimate stake harvest the farm's **entire 4.53 billion ZABU** reward reserve.

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable token source: [SPORE.sol](sources/SPORE_6e7f5C/SPORE.sol).
> The farm (`0xf61b…`) is verified on Snowtrace as `ZABUFarm` (solc 0.6.12, optimizer
> off): [ZABUFarm.sol](patch/verified/ZABUFarm.sol). It is a SushiSwap-style MasterChef that uses
> `lpToken.balanceOf(address(this))` as `lpSupply`.

---

## Key info

| | |
|---|---|
| **Loss** | **4,526,636,431 ZABU** drained from the farm, dumped for **+1,089.39 WAVAX** net profit (≈ $70K at the time) |
| **Vulnerable contract** | `ZABUFarm` (MasterChef-style farm) — [`0xf61b4f980A1F34B55BBF3b2Ef28213Efcc6248C4`](https://snowtrace.io/address/0xf61b4f980A1F34B55BBF3b2Ef28213Efcc6248C4) (pid **38** = SPORE pool) |
| **Enabling token** | SPORE (`Spore.Finance`, 6% fee-on-transfer) — [`0x6e7f5C0b9f4432716bDd0a77a3601291b9D9e985`](https://snowtrace.io/address/0x6e7f5C0b9f4432716bDd0a77a3601291b9D9e985#code) |
| **Reward token (stolen)** | ZABU — [`0xDd453dBD253fA4E5e745047d93667Ce9DA93bbCF`](https://snowtrace.io/address/0xDd453dBD253fA4E5e745047d93667Ce9DA93bbCF) |
| **Pools touched** | Pangolin SPORE/WAVAX `0x0a63179a8838b5729E79D239940d7e29e40A0116`; Pangolin SPORE/PNG `0xad24a72ffE0466399e6F69b9332022a71408f10b` (flash-swap sources) |
| **Router** | Pangolin Router `0xE54Ca86531e17Ef3616d22Ca28b0D458b6C89106` |
| **Attacker** | EOA `0xC5bf657eF53e3F61f1a8a07A3c7b3F4271e4D5db` (per SlowMist); helper contract created in PoC via `create2` |
| **Chain / fork block / date** | Avalanche C-Chain / **4,177,751** / Sept 12, 2021 |
| **Compilers** | ZABUFarm: Solidity **v0.6.12** (optimizer off); SPORE: Solidity **v0.7.6** (optimizer 1, 200 runs); Pangolin pairs / PNG: v0.5.16; PoC harness: ^0.8.10 |
| **Bug class** | Accounting integrity — MasterChef reward-per-share derived from manipulable live LP-token balance + fee-on-transfer mismatch |

---

## TL;DR

ZABU Finance ran a standard SushiSwap-style **MasterChef** farm. For each pool, the per-share
reward accumulator is updated as

```
accRewardPerShare += (reward * 1e12) / lpSupply
```

where the MasterChef reads `lpSupply = lpToken.balanceOf(address(this))` **at the moment of the
update** — the live balance, not a stored snapshot.

Pool **38** accepted **SPORE**, a deflationary token that charges **6% on every transfer**
(3% burned, 3% reflected to holders — see [SPORE.sol:639](sources/SPORE_6e7f5C/SPORE.sol#L639)).
Two independent flaws compose:

1. **Deposit/withdraw accounting mismatch.** The farm credits `user.amount += _amount` (the *stated*
   amount) and on withdrawal sends `_amount` back, but only 94% of a deposit
   arrives. So an attacker can `deposit(x)` then `withdraw(x)` in a loop: the farm's recorded liabilities
   stay fixed while its **actual SPORE balance drops by about 6% of `x` per round-trip** (it receives
   `0.94·x` and sends out `x`), with `x` far larger than the farm's own balance. After a
   handful of cycles the farm's SPORE balance — i.e. `lpSupply` — collapses from **383,898 SPORE to 3
   wei**.

2. **`accRewardPerShare` derives from that collapsed balance.** With `lpSupply ≈ 0`, the divisor in
   the accumulator update becomes minuscule, so `accRewardPerShare` blows up to an astronomical value.

The attacker had earlier parked a tiny **legitimate** SPORE stake in the same pool. When that stake
finally harvests, `pending = user.amount * accRewardPerShare / 1e12` is computed against the inflated
accumulator and pays out the farm's **entire ZABU treasury — 4,526,636,431 ZABU**. The attacker
swaps the ZABU for WAVAX and walks away with **+1,089.39 WAVAX** of pure profit, after fully
repaying the Pangolin flash-swaps that funded the loop.

---

## Background — the moving parts

**SPORE (`Spore.Finance`)** is a reflection/deflationary ERC-20 (the "SafeMoon-style" pattern). Its
fee logic is fixed at **6%** of every transfer:

```solidity
// sources/SPORE_6e7f5C/SPORE.sol:638-642
function _getTValues(uint256 tAmount) private pure returns (uint256, uint256) {
    uint256 tFee = tAmount.div(100).mul(6);      // 6% fee on EVERY transfer
    uint256 tTransferAmount = tAmount.sub(tFee); // recipient gets only 94%
    return (tTransferAmount, tFee);
}
```

Half of the fee is reflected to holders and half is effectively removed from circulation, so a
holder that sends `x` SPORE delivers only `0.94·x` to the recipient. This is the single property the
whole attack hinges on: **`SPORE.balanceOf(farm)` shrinks every time SPORE moves in or out of the
farm.**

**`ZABUFarm` (`0xf61b…`, pid 38)** is a MasterChef clone. Each
`deposit`/`withdraw`:
- calls `updatePool(38)`, which does `accRewardPerShare += reward·1e12 / SPORE.balanceOf(farm)`. It
  mints nothing: `safeTokenTransferReward()` checks that the farm holds enough ZABU and pays an extra
  25% of the reward out of it, 15% to the dev address and 10% to the community address;
- on deposit, pulls SPORE via `transferFrom` and credits `user.amount += _amount` (the argument,
  **not** the net amount received);
- on withdraw, sends `_amount` SPORE back and pays `pending` ZABU.

Critically the farm pays its ZABU rewards out of a **pre-funded balance it holds** — at the fork
block it custodied **4,526,637,643 ZABU** ([output.txt:150](output.txt)) — and `safeTokenTransfer`
caps a payout at "whatever ZABU the farm currently holds." So an inflated `pending` simply drains the
whole reserve rather than reverting.

On-chain state read at the fork block (from the trace):

| Parameter | Value | Source |
|---|---|---|
| SPORE fee | 6% per transfer (3% burn / 3% reflect) | [SPORE.sol:639](sources/SPORE_6e7f5C/SPORE.sol#L639) |
| Farm ZABU balance (the prize) | 4,526,637,643 ZABU | [output.txt:150](output.txt) |
| Farm SPORE balance (`lpSupply`) before attack | 383,898.46 SPORE | [output.txt:139](output.txt) |
| Pangolin SPORE/WAVAX reserves | 2,117,388 SPORE / 5,220.82 WAVAX | [output.txt:27](output.txt) |
| Pangolin SPORE/PNG reserves | 66,963 SPORE / 1,069,402 PNG | [output.txt:29](output.txt) |

---

## The vulnerable code

### 1. SPORE burns value on every hop (the enabler)

```solidity
// sources/SPORE_6e7f5C/SPORE.sol:638-642
function _getTValues(uint256 tAmount) private pure returns (uint256, uint256) {
    uint256 tFee = tAmount.div(100).mul(6);
    uint256 tTransferAmount = tAmount.sub(tFee);
    return (tTransferAmount, tFee);
}
```

The trace shows this directly: when the farm `transferFrom`s `2,999,659,059…` SPORE from the
attacker, only `2,819,679,515…` is delivered (a 6% haircut)
([output.txt:166-167](output.txt)). When the farm later `transfer`s the same `_amount` back, again
only 94% arrives ([output.txt:189-190](output.txt)). The fee on the way in is the farm's loss: it was
credited as if it had arrived. The fee on the way out is the attacker's.

### 2. `ZABUFarm` — `lpSupply` taken from the live balance, deposits credited by argument (the bug)

The offending lines, from the verified source
([ZABUFarm.sol:733-782](patch/verified/ZABUFarm.sol#L733-L782), shortened):

```solidity
function updatePool(uint256 _pid) public {
    ...
    uint256 lpSupply = pool.lpToken.balanceOf(address(this));   // ⚠️ live, manipulable balance
    if (lpSupply == 0) { pool.lastRewardBlock = block.number; return; }
    uint256 multiplier = getMultiplier(pool.lastRewardBlock, block.number);
    uint256 reward = multiplier.mul(rewardPerBlock).mul(pool.allocPoint).div(totalAllocPoint);
    safeTokenTransferReward(reward);                            // 15% dev + 10% community share
    pool.accRewardPerShare = pool.accRewardPerShare.add(reward.mul(1e12).div(lpSupply)); // ⚠️ tiny divisor inflates it
    pool.lastRewardBlock = block.number;
}

function deposit(uint256 _pid, uint256 _amount) public {
    ...
    pool.lpToken.safeTransferFrom(address(msg.sender), address(this), _amount);
    user.amount = user.amount.add(_amount);                     // ⚠️ credits the stated amount, not net-of-fee
    user.rewardDebt = user.amount.mul(pool.accRewardPerShare).div(1e12);
}
```

Two assumptions break at once:
- `lpToken.balanceOf(address(this))` is assumed to equal the sum of all `user.amount`. For a
  fee-on-transfer token it does **not** — the balance is always lower, and an attacker can push it
  arbitrarily low.
- `user.amount += _amount` records more than the farm actually received, so the books over-state the
  attacker's share *and* the farm can never honestly return everyone's principal.

---

## Root cause — why it was possible

> **A MasterChef must never treat a fee-on-transfer token's live `balanceOf` as the authoritative
> share supply.** SPORE's 6% transfer fee lets an attacker make the farm's recorded liabilities and
> its actual token balance diverge without limit. Because the reward accumulator divides by that
> shrinking balance, the attacker manufactures an unbounded `accRewardPerShare` and redeems it against a
> stake they pre-positioned — converting the farm's entire reward treasury into their own.

The composition of design decisions:

1. **`lpSupply = balanceOf(address(this))`.** Live balance, not a stored `pool.totalDeposits`. This
   single choice means any operation that moves the LP token in/out of the farm changes the reward
   math.
2. **Deflationary token whitelisted as an LP/stake token.** SPORE's fee means deposits and
   withdrawals are lossy, so `balanceOf(farm)` can be driven toward zero by churning.
3. **`user.amount += _amount` with no measure-actual-received.** A safe MasterChef for fee tokens
   measures `balanceAfter - balanceBefore` and credits that. ZABU credited the raw argument, letting
   the attacker repeatedly deposit/withdraw the *same nominal* amount while real balance evaporated.
4. **Permissionless, same-block churning.** `deposit`/`withdraw` are unrestricted and have no
   per-block or cooldown guard, so the balance-collapse loop runs entirely inside one transaction
   (funded by Pangolin flash-swaps, repaid before the tx ends).

---

## Preconditions

- The ZABU farm has a SPORE pool (pid 38) that is **pre-funded with ZABU rewards** the farm pays from
  its own balance (4.53B ZABU held).
- SPORE is fee-on-transfer (always true — fee is a hard-coded 6%).
- The attacker needs an existing **small legitimate stake** in the pool to harvest against the
  inflated accumulator. The PoC seeds this with `depositSPORE()` (380 SPORE credited, ≈357 received) one step before the
  loop ([ZABU_exp.sol:34-45](test/ZABU_exp.sol#L34-L45)).
- Working SPORE to run the deposit/withdraw collapse loop. The PoC sources it **flash-loan-style**
  via two nested Pangolin flash-swaps (`PangolinPair1.swap` → `pangolinCall` → `PangolinPair2.swap`),
  so no real principal is risked — everything is repaid intra-transaction
  ([ZABU_exp.sol:96-150](test/ZABU_exp.sol#L96-L150)).
- Time must pass between the seed deposit and the harvest so emissions accumulate; the PoC advances
  the block number with `cheats.roll(...)` ([ZABU_exp.sol:94-98](test/ZABU_exp.sol#L94-L98)).

---

## Attack walkthrough (with on-chain numbers from the trace)

The PoC deploys a helper `depositToken` contract via `create2`, seeds a small legitimate SPORE stake,
then uses a Pangolin flash-swap chain to obtain bulk SPORE and run the balance-collapse loop, and
finally harvests.

| # | Step | What happens | Ground-truth numbers (trace) |
|---|------|--------------|------------------------------|
| 0 | **Read state** | Snapshot Pangolin reserves; farm holds 4.53B ZABU, 383,898 SPORE | Pair1 2.117M SPORE/5,220 WAVAX; Pair2 66,963 SPORE/1.069M PNG ([:27-29](output.txt)); farm SPORE 383,898 ([:139](output.txt)) |
| 1 | **Seed legit stake** — `depositSPORE()` buys SPORE with 1 WAVAX and stakes it | Helper buys 380.0 SPORE (404.2 received pre-buy-fee), stakes them; the farm receives 357.2 but credits the full 380.0 | swap out 380.0 SPORE ([:88](output.txt)); `deposit(38, 380.0)` → farm receives 357.2 ([:97-99](output.txt)) |
| 2 | **roll +900 blocks** | Let emissions accrue for the seeded stake | `roll(4178651)` ([:114](output.txt)) |
| 3 | **Flash-swap Pair1** — borrow ~2.116M SPORE from SPORE/WAVAX pair | `PangolinPair1.swap(2,116,985 SPORE, 0, …)` triggers `pangolinCall` | swap out 2.116M SPORE ([:118-120](output.txt)) |
| 4 | **Nested flash-swap Pair2** — inside callback, borrow 1.069M PNG-worth → 1.005M SPORE from SPORE/PNG pair | second `pangolinCall` now holds bulk SPORE to churn | swap out 1.069M SPORE ([:128-130](output.txt)) |
| 5 | **Collapse loop** — `while(SPORE.balanceOf(farm) > 1000) { deposit(x); withdraw(x); }` | Each round-trip takes about 6% of `x` out of the farm's SPORE | farm SPORE: 383,898 → 210,073 → 45,529 → 19,929 → 345.8 → 0.0199 → **3 wei** ([:203,246,336,381,426](output.txt)) |
| 6 | **Repay both flash-swaps** | Return PNG to Pair2 and WAVAX to Pair1 with fee | `Sync` Pair2 / Pair1 repaid ([:429-436, tail](output.txt)) |
| 7 | **roll +1001 blocks** | More emissions accrue — now against `lpSupply ≈ 3 wei` | `roll(4179652)` (tail [output.txt](output.txt)) |
| 8 | **Harvest** — `withdrawSPORE()` withdraws 3 wei of the seeded position (all the SPORE the farm has left) | `updatePool` inflates `accRewardPerShare` (÷ ~3 wei); `pending` drains the farm's whole ZABU balance | farm `transfer(helper, 4,526,636,431 ZABU)` ([:546](output.txt)) |
| 9 | **Dump ZABU** — `sellZABU()` swaps all 4.53B ZABU → WAVAX | Sold via ZABU/WAVAX pair `0xe741…` | `swap` out 3,589.39 WAVAX ([tail](output.txt)) |

Net WAVAX after repaying everything and netting the 2,500 WAVAX bankroll the harness pre-funded:
**+1,089.39 WAVAX** ([output.txt:619](output.txt)).

### Why the loop drains the farm

Each iteration: `deposit(x)` sends `x` SPORE in → the farm receives `0.94x` (6% fee) but books `x`;
`withdraw(x)` then sends the full `x` out of the farm. Net effect per round-trip: the farm's real SPORE
balance falls by about 6% of `x`. The first two rounds churn 3.0M and 2.8M SPORE, so each removes about
170,000 SPORE from a farm that held 383,898, while every `user.amount` it records nets to zero.
The `while` guard
([ZABU_exp.sol:129](test/ZABU_exp.sol#L129)) runs until the farm's SPORE balance is below 1000 wei —
the trace shows it reaching **3 wei**.

### Why one tiny stake harvests billions

After the loop, `lpSupply = SPORE.balanceOf(farm) ≈ 3 wei`. The next `updatePool` does
`accRewardPerShare += reward·1e12 / 3`, an enormous increment. The seeded position's
`pending = user.amount · accRewardPerShare / 1e12` therefore exceeds the farm's entire ZABU reserve, and
`safeTokenTransfer` pays out everything the farm holds: **4,526,636,431 ZABU**.

---

## Profit / loss accounting

| Item | Amount | Source |
|---|---:|---|
| ZABU drained from farm | 4,526,636,431.42 ZABU | [output.txt:6, :546](output.txt) |
| ZABU sold → WAVAX received | 3,589.39 WAVAX | [tail swap](output.txt) |
| Net attacker profit (after flash-swap repayment & bankroll netting) | **+1,089.39 WAVAX** | [output.txt:7, :619](output.txt) |
| Loser | ZABU farm depositors / protocol treasury (reward reserve emptied) | — |

The Pangolin flash-swaps (SPORE/WAVAX and SPORE/PNG) are fully repaid inside the transaction, so the
attack requires effectively **no upfront capital** beyond gas — the WAVAX bankroll in the PoC is only
plumbing for the PNG repayment leg and nets back out.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as "Attacker (helper contract)"
    participant R as "Pangolin Router"
    participant P1 as "Pair SPORE/WAVAX"
    participant P2 as "Pair SPORE/PNG"
    participant S as "SPORE (6% fee)"
    participant F as "ZABUFarm (pid 38)"

    Note over F: "Holds 4.53B ZABU rewards<br/>SPORE balance = 383,898 (= lpSupply)"

    rect rgb(232,245,233)
    Note over A,F: "Step 1 — seed a tiny legit stake"
    A->>R: "swap 1 WAVAX -> 380 SPORE"
    A->>F: "deposit(38, 380)"
    F->>S: "transferFrom -> farm receives 357 (6% fee)"
    Note over A: "roll +900 blocks (let emissions accrue)"
    end

    rect rgb(255,243,224)
    Note over A,F: "Step 2 — borrow bulk SPORE via nested flash-swaps"
    A->>P1: "swap(2.116M SPORE out)"
    P1-->>A: "pangolinCall()"
    A->>P2: "swap(1.069M PNG -> 1.005M SPORE out)"
    P2-->>A: "pangolinCall()"
    end

    rect rgb(255,235,238)
    Note over A,F: "Step 3 — collapse the farm's SPORE balance"
    loop "while SPORE.balanceOf(farm) > 1000"
        A->>F: "deposit(38, x)"
        A->>F: "withdraw(38, x)"
        Note over F: "farm loses ~6% of x each round-trip"
    end
    Note over F: "SPORE balance: 383,898 -> 3 wei  (lpSupply ~= 0)"
    end

    rect rgb(227,242,253)
    Note over A,F: "Step 4 — repay flash-swaps"
    A->>P2: "return PNG (+fee)"
    A->>P1: "return WAVAX (+fee)"
    Note over A: "roll +1001 blocks"
    end

    rect rgb(243,229,245)
    Note over A,F: "Step 5 — harvest against inflated accRewardPerShare"
    A->>F: "withdraw(38, 3 wei)  (from the seeded stake)"
    F->>F: "updatePool: accRewardPerShare += reward*1e12 / 3"
    F-->>A: "pending = 4,526,636,431 ZABU"
    A->>R: "sell 4.53B ZABU -> 3,589 WAVAX"
    end

    Note over A: "Net +1,089.39 WAVAX"
```

### The flaw inside `updatePool` / `deposit`

```mermaid
flowchart TD
    Start(["deposit / withdraw on pid 38 — permissionless"]) --> UP["updatePool(38)"]
    UP --> LS{"lpSupply = SPORE.balanceOf(farm)"}
    LS -->|"normal: 383,898"| Acc1["accRewardPerShare += reward*1e12 / 383,898<br/>(tiny, correct increment)"]
    LS -->|"after churn: 3 wei"| Acc2["⚠️ accRewardPerShare += reward*1e12 / 3<br/>(astronomical increment)"]
    Acc2 --> Pend["pending = user.amount * accRewardPerShare / 1e12<br/>≥ entire ZABU reserve"]
    Pend --> Pay["safeTokenTransfer(user, min(pending, farmBalance))<br/>= 4,526,636,431 ZABU"]
    Pay --> Drain(["Farm reward treasury emptied"])

    style Acc2 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Drain fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style LS fill:#fff3e0,stroke:#ef6c00
```

### Why `lpSupply` collapses — fee-on-transfer round-trip

```mermaid
stateDiagram-v2
    direction LR
    [*] --> S0
    S0: "farm SPORE 383,898"
    S1: "210,073"
    S2: "45,529"
    S3: "19,929"
    S4: "345.8"
    S5: "0.0199"
    S6: "3 wei  (lpSupply ~= 0)"
    S0 --> S1: "deposit(x)+withdraw(x)<br/>receives 0.94x, sends x"
    S1 --> S2: "round-trip"
    S2 --> S3: "round-trip"
    S3 --> S4: "round-trip"
    S4 --> S5: "round-trip"
    S5 --> S6: "round-trip"
    S6 --> [*]: "while-guard exits (<1000)"
```

---

## Remediation

1. **Do not use a fee-on-transfer token as a MasterChef stake/LP token** unless the farm explicitly
   measures the *actual* amount received:
   ```solidity
   uint256 before = lpToken.balanceOf(address(this));
   lpToken.safeTransferFrom(msg.sender, address(this), _amount);
   uint256 received = lpToken.balanceOf(address(this)) - before;
   user.amount += received;        // credit net-of-fee
   pool.totalDeposits += received;
   ```
2. **Track `lpSupply` as a stored accumulator (`pool.totalDeposits`), never `balanceOf(address(this))`.**
   The reward math must be insensitive to balance changes caused by transfer fees, donations, or
   self-transfers. This single change neutralizes the whole attack class.
3. **Guard against same-block churn / sandwiching.** Add a per-account deposit→withdraw cooldown, or
   a minimum staking duration, so an attacker cannot collapse the balance and harvest in one
   transaction.
4. **Bound reward payouts to honest emissions.** `safeTokenTransfer` happily paying out the entire
   reserve masks the bug; a sanity cap (e.g. `pending` cannot exceed expected emissions since
   `lastRewardBlock`) would have reverted the inflated harvest.
5. **Maintain a token allow-list / risk review** for which assets a farm accepts; deflationary and
   rebasing tokens require the explicit accounting in (1)–(2) before they can be safely farmed.

---

## Fix

**Credit the SPORE the farm actually received on deposit.** `deposit()` reads the pool token's
balance before and after `safeTransferFrom` and credits `user.amount` with the difference instead
of the requested `_amount` (the `Deposit` event now logs that amount too). Nothing else changes:
no storage slot or struct field is added, and every function signature stays the same.

```diff
             uint256 pending = user.amount.mul(pool.accRewardPerShare).div(1e12).sub(user.rewardDebt);
             safeTokenTransfer(msg.sender, pending);
         }
+        uint256 balanceBefore = pool.lpToken.balanceOf(address(this));
         pool.lpToken.safeTransferFrom(address(msg.sender), address(this), _amount);
+        _amount = pool.lpToken.balanceOf(address(this)).sub(balanceBefore);
         user.amount = user.amount.add(_amount);
         user.rewardDebt = user.amount.mul(pool.accRewardPerShare).div(1e12);
         emit Deposit(msg.sender, _pid, _amount);
```

**Why it stops the exploit.** The collapse loop works only because `deposit(x)` books `x` while
the farm receives about `0.94x`, and `withdraw(x)` then pays the full `x` out of the other
stakers' SPORE. With the fix, `deposit(x)` books what arrived, so the loop's first `withdraw(x)`
fails `require(user.amount >= _amount, "withdraw: not good")`. That reverts both Pangolin flash
swaps, and the farm's SPORE balance (the `lpSupply` that `updatePool()` divides by) stays at
383,164.83 SPORE instead of falling to 3 wei. The PoC's harvest call (`withdraw` of the farm's
whole SPORE balance against a 357-SPORE stake) reverts with the same message: the helper gets 0
ZABU and the farm keeps all 4,526,637,643.79 ZABU. Because deposits now credit only what arrives
and withdrawals pay out exactly what is debited, the farm's SPORE balance can no longer drop below
the sum of the stakes.

**Provenance.** [SlowMist's analysis](https://slowmist.medium.com/brief-analysis-of-zabu-finance-being-hacked-44243919ea29)
gives the cause (the farm credits the amount the user submits, not what it received from the
deflationary SPORE) and recommends recording the contract's actual balance change before and after
the transfer; [Halborn](https://halborn.com/explained-the-zabu-finance-hack-september-2021/) says the
same. ZABU's own response was operational (rewards set to zero so users could withdraw, a v2 token
and farm announced) and no fixed farm source was published, so this code change is ours, following
that recommendation. Remediation item 2 above (a stored per-pool total instead of
`balanceOf(address(this))`) would need a new `PoolInfo` field, which shifts every `poolInfo[]`
entry; once deposits credit only what arrives it is not needed to stop this attack. The verified
source recompiles to the deployed runtime apart from the metadata hash.

**Verified with Foundry.** The original verified source is
[patch/verified/ZABUFarm.sol](patch/verified/ZABUFarm.sol), the patched copy
[patch/src/ZABUFarm.sol](patch/src/ZABUFarm.sol) ([patch/fix.diff](patch/fix.diff)).
[patch/build-runtime.py](patch/build-runtime.py) checks that the original reproduces the deployed
runtime and compiles the patched copy into `patch/runtime/0xf61b…48c4.hex`, which
[test/ZABU_patch.sol](test/ZABU_patch.sol) etches over the farm at the PoC's fork block.

```bash
python3 patch/build-runtime.py
_shared/run_poc.sh 2021-09-ZABU_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_rewardReserveDrained` (control, original code) | PASS: farm SPORE churned to 3 wei; the seeded stake harvests 4,526,636,431.42 ZABU, farm left with 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: flash swap reverts with `withdraw: not good`; farm keeps 383,164.83 SPORE and 4,526,637,643.79 ZABU; helper gets 0 ZABU |
| `test_patched_honestStakeCreditsReceivedAndHarvests` (functionality) | PASS: 380.02 SPORE sent, 357.30 received and credited; after 900 blocks the full position withdraws and harvests 2.14 ZABU, equal to `pendingRewards()` |

The EVM Playground above has no Patched mode for this page: the farm's source is verified on
Snowtrace but not available through the explorer API the Playground uses, so the
Playground has no source view of the farm to patch.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has several
unrelated PoCs that fail to compile under `forge test`'s whole-project build).

```bash
_shared/run_poc.sh 2021-09-ZABU_exp -vvvvv
```

- RPC: an **Avalanche C-Chain archive** endpoint is required (fork block 4,177,751, Sept 2021); most
  public RPCs prune state this old.
- Result: `[PASS] testExploit()`.

Expected tail:

```
Ran 1 test for test/ZABU_exp.sol:ContractTest
[PASS] testExploit() (gas: 2202040)
Logs:
  Attacker ZABU profit after exploit: 4526636431.415163855101056745
  Attacker WAVAX profit after exploit: 1089.392961073007350985

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*References: SlowMist — "Brief Analysis of ZABU Finance Being Hacked"
(https://slowmist.medium.com/brief-analysis-of-zabu-finance-being-hacked-44243919ea29). The root
cause is the classic MasterChef-meets-fee-on-transfer reward-inflation bug: per-share rewards derived
from a manipulable live LP-token balance.*
