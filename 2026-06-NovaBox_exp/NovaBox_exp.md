# NovaBox Exploit — A Deposit Earns Dividends from Its Own Fee

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/incorrect-order-of-operations

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). The fork is served offline from the local
> `anvil_state.json`, so no public archive RPC is needed.
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [NovaBox.sol](sources/NovaBox_bc4191/NovaBox.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **56.73 ETH** drained from the NovaBox dividend pot (~56.729621359923131444 ETH net profit asserted by the PoC, [output.txt:1540](output.txt)) |
| **Vulnerable contract** | `NovaBox` — [`0xbc4191167D4B0251cAB5201a527Daa8a7d3846b0`](https://etherscan.io/address/0xbc4191167D4B0251cAB5201a527Daa8a7d3846b0#code) |
| **Victim pool/vault** | `NovaBox` itself — it both holds the contributed ETH and pays the dividends (self-victim) |
| **Dividend token** | `NovaChain (NOVA)` — [`0x72FBc0fc1446f5AcCC1B083F0852a7ef70a8ec9f`](https://etherscan.io/address/0x72FBc0fc1446f5AcCC1B083F0852a7ef70a8ec9f#code) |
| **Attacker EOA** | [`0x3690c5EFc63eeA1167c4d92a3f2dD8afdb85C294`](https://etherscan.io/address/0x3690c5EFc63eeA1167c4d92a3f2dD8afdb85C294) |
| **Attacker contract** | `0xB50bE385f6EB02aE379DA3D3A1BB58a0dc260858` |
| **Attack tx** | [`0x0cfa357e9e4db1540246f17cb6bfa0634ff8727d7cf241b63fb22605021c8844`](https://etherscan.io/tx/0x0cfa357e9e4db1540246f17cb6bfa0634ff8727d7cf241b63fb22605021c8844) |
| **Flash source** | Aave V3 Pool — `0x87870Bca3F3fD6335C3F4ce8392D69350B4fA4E2` (427.5 WETH, 0.05% premium) |
| **Chain / block / date** | Ethereum mainnet / fork @ 25,281,767 / June 2026 |
| **Compiler / optimizer** | Solidity v0.4.25 (`+commit.59dbf8f1`), optimizer **enabled, 200 runs** (per `_meta.json`) |
| **Bug class** | Wrong order in the dividend accounting: a deposit first saves the depositor's **checkpoints**, then distributes its own fee, and then adds the new stake. The next settlement pays the whole new stake a share of this fee, although the fee was divided by a total that didn't include the stake |

---

## TL;DR

1. `NovaBox` is a 2018-era "ETH+NOVA dividend box" written in Solidity 0.4.25. Depositing ETH or NOVA
   levies an 11% fee; the fee is distributed to existing dual-asset depositors via a points-based
   accumulator (`total4EthDivPoints` / `total6EthDivPoints` and the token equivalents,
   [NovaBox.sol:162-176](sources/NovaBox_bc4191/NovaBox.sol#L162-L176)).

2. To receive dividends an address must hold **both** ETH and NOVA contributions and be in the
   investor list (`addedToList[addr] == true`). An address is added to the list by `addToList`
   ([NovaBox.sol:242-254](sources/NovaBox_bc4191/NovaBox.sol#L242-L254)).

3. The ETH-deposit fallback works in the wrong order ([NovaBox.sol:288-317](sources/NovaBox_bc4191/NovaBox.sol#L288-L317)).
   First, `updateAccount(sender)` sets the sender's `last*DivPoints` to the current totals. Then `distributeEth`
   raises `total4EthDivPoints` by the deposit's own 4% fee, divided by the **old** `_totalWei` (~44.62 ETH). Only
   after that, 89% of the deposit is added to `contributionsEth[sender]`.

4. On the next `updateAccount` (inside `withdrawEth`, [NovaBox.sol:325](sources/NovaBox_bc4191/NovaBox.sol#L325)),
   `eth4DivsOwing` ([NovaBox.sol:182-193](sources/NovaBox_bc4191/NovaBox.sol#L182-L193)) computes
   `contribution × (currentTotal − checkpoint)`. The contribution is now the full 380.475 ETH, and the difference is
   the jump from the deposit's own fee: 380.475 × 17.1 / 44.62 = **145.82 ETH**. The fee was only 17.1 ETH. The rest
   is the money of the other members.

5. This would also work from a normal wallet, and for an address that is already on the list. The attacker needs a
   contract only because of the flash loan. Contracts are supposed to be blocked from depositing ETH: the fallback requires
   `extcodesize(msg.sender) == 0` ([NovaBox.sol:278-283](sources/NovaBox_bc4191/NovaBox.sol#L278-L283)).
   The attacker gets around this by doing **all** of the deposit/withdraw work from inside a
   `NovaConstructorHelper` **constructor** ([NovaBox_exp.sol:195-217](test/NovaBox_exp.sol#L195-L217)) —
   while a contract is being constructed it has **zero deployed code**, so `extcodesize` reads 0.

6. Funded by a 427.5 WETH Aave V3 flash loan ([output.txt:1613](output.txt)), the helper seeds 0.001
   NOVA, `depositTokens`, deposits 427.5 ETH through the fallback, then `withdrawEth` — pulling back the
   89% principal (338.62 ETH) **plus 145.82 ETH of dividends from its own fee** ([output.txt:1709](output.txt)).

7. After repaying the flash loan (427.5 + 0.21375 premium) the attacker keeps the difference:
   **56.729621359923131444 ETH** ([output.txt:1540](output.txt)), asserted `> 50 ETH` by the PoC
   ([NovaBox_exp.sol:98](test/NovaBox_exp.sol#L98), [NovaBox_exp.sol:112](test/NovaBox_exp.sol#L112)).

---

## Background — what NovaBox does

`NovaBox` ([source](sources/NovaBox_bc4191/NovaBox.sol)) is a small ETH/NOVA "dividend box" with an
explicit fee policy documented in its own header comment
([NovaBox.sol:115-130](sources/NovaBox_bc4191/NovaBox.sol#L115-L130)):

- **11% in/out fee on ETH and on NOVA.** Of each 11% ETH fee, 6% goes to NOVA holders, 4% to ETH
  holders, 1% to a fixed `owner` address. NOVA fees split the same way, with 1% airdropped.
- **Dual-asset rule.** *"you need to have both nova and eth to get dividends."* Only addresses that
  have contributed **both** ETH and NOVA are added to the investor list and accrue dividends.
- **Points-based dividend accounting.** Rather than iterate the investor list, NovaBox maintains four
  global accumulators that grow each time a fee is distributed:

  | Accumulator | Grows on | Distribution basis |
  |---|---|---|
  | `total4EthDivPoints` | ETH-fee 4% leg | `_4percent × 1e18 / _totalWei` ([NovaBox.sol:445](sources/NovaBox_bc4191/NovaBox.sol#L445)) |
  | `total6EthDivPoints` | ETH-fee 6% leg | `_6percent × 1e18 / _totalTokens` ([NovaBox.sol:448](sources/NovaBox_bc4191/NovaBox.sol#L448)) |
  | `total4TokenDivPoints` | NOVA-fee 4% leg | `_4percent × 1e18 / _totalWei` ([NovaBox.sol:431](sources/NovaBox_bc4191/NovaBox.sol#L431)) |
  | `total6TokenDivPoints` | NOVA-fee 6% leg | `_6percent × 1e18 / _totalTokens` ([NovaBox.sol:434](sources/NovaBox_bc4191/NovaBox.sol#L434)) |

  A user's owed ETH dividend is `contributionsToken × (total6Eth − last6Eth[user]) / 1e18`
  (the NOVA-weighted 6% leg) plus `contributionsEth × (total4Eth − last4Eth[user]) / 1e18`
  (the ETH-weighted 4% leg) ([NovaBox.sol:182-193](sources/NovaBox_bc4191/NovaBox.sol#L182-L193)). The
  `last*DivPoints[user]` mappings are the per-user *checkpoints* — the accumulator value the last time
  the user was settled. The scheme is only correct if a user's contribution never changes
  between a rise of the accumulator and the next checkpoint. Otherwise a stake is paid for a fee that was
  divided by a total without this stake.

On-chain state observed at the fork block, reconstructed from the trace (all values raw 18-decimal
wei; the contract pre-existed real depositors, so the global accumulators were already non-zero):

| Parameter | Value | Note |
|---|---|---|
| `pointMultiplier` | `1e18` | fixed-point scale ([NovaBox.sol:160](sources/NovaBox_bc4191/NovaBox.sol#L160)) |
| ETH fee split | 6% NOVA / 4% ETH / 1% owner | of an 11% gross fee on each deposit/withdraw |
| `_totalWei` before attack (slot 9) | `0x…026b311f1ddc6fc040` ≈ 44.62 ETH | denominator for the 4% ETH leg ([output.txt:1693](output.txt)) |
| `_totalTokens` before attack (slot 8) | `0x…46a7de528a3c1f68fbb4` ≈ 333,662 NOVA | denominator for the 6% ETH leg ([output.txt:1702](output.txt)) |
| `lastIndex` before attack (slot 6) | `133` | 133 existing dual-asset investors ([output.txt:1692](output.txt)) |
| NOVA seed used by attacker | `1000000000000000` (1e15 = 0.001 NOVA) | ([output.txt:1596](output.txt)) |
| Owner 1% sink | `0x01e806d7FCA11320E96480f7a6E55ad98356237a` | receives the 1% legs ([output.txt:1689](output.txt)) |

The pre-attack `_totalWei` of only ~44.62 ETH is decisive: when the attacker deposits 427.5 ETH, the
4%/6% legs of that deposit's fee are divided across a tiny `_totalWei`/`_totalTokens` base, producing a
large *per-unit* jump in the accumulators. The attacker's checkpoint is from before the jump and their
contribution is from after it, so they are paid 8.5 times the 4% fee they paid in.

---

## The vulnerable code

### 1. The dividend-owed formula keys off `last*DivPoints` checkpoints

```solidity
function eth6DivsOwing(address _addr) public view returns (uint) {
    if (!addedToList[_addr]) return 0;
    uint newEth6DivPoints = total6EthDivPoints.sub(last6EthDivPoints[_addr]);

    return contributionsToken[_addr].mul(newEth6DivPoints).div(pointMultiplier);
}

function eth4DivsOwing(address _addr) public view returns (uint) {
    if (!addedToList[_addr]) return 0;
    uint newEth4DivPoints = total4EthDivPoints.sub(last4EthDivPoints[_addr]);
    return contributionsEth[_addr].mul(newEth4DivPoints).div(pointMultiplier);
}
```
([NovaBox.sol:182-193](sources/NovaBox_bc4191/NovaBox.sol#L182-L193))

The payout equals `contribution × (currentAccumulator − userCheckpoint)`. The formula assumes that the
contribution was the same during the whole period. If the accumulator rises first and the contribution grows
afterwards, the new part is paid for a period in which it didn't exist.

### 2. `updateAccount` pays and saves the checkpoints

```solidity
function updateAccount(address account) private {
    uint owingEth6 = eth6DivsOwing(account);
    uint owingEth4 = eth4DivsOwing(account);
    uint owingEth  = owingEth4.add(owingEth6);
    ...
    if (owingEth > 0) {
      account.transfer(owingEth);          // ← pays out ETH dividends
    }
    ...
    last6EthDivPoints[account] = total6EthDivPoints;
    last4EthDivPoints[account] = total4EthDivPoints;
    last6TokenDivPoints[account] = total6TokenDivPoints;
    last4TokenDivPoints[account] = total4TokenDivPoints;

    emit DividendsTransferred(account, owingEth, owingToken);
}
```
([NovaBox.sol:212-238](sources/NovaBox_bc4191/NovaBox.sol#L212-L238))

When `addedToList[account] == false`, every `*DivsOwing` helper returns `0`, so `updateAccount` pays
nothing, but it **does** write `last*DivPoints[account] = total*DivPoints`. So the checkpoints of a new member are
not empty or old. They are the totals from the moment just *before* the current deposit's fee is distributed
(see below).

### 3. `addToList` makes the member eligible

```solidity
function addToList(address sender) private {
    addedToList[sender] = true;
    // if the sender is not in the list
    if (indexes[sender] == 0) {
      _totalTokens = _totalTokens.add(contributionsToken[sender]);
      _totalWei = _totalWei.add(contributionsEth[sender]);

      // add the sender to the list
      lastIndex++;
      addresses[lastIndex] = sender;
      indexes[sender] = lastIndex;
    }
}
```
([NovaBox.sol:242-254](sources/NovaBox_bc4191/NovaBox.sol#L242-L254))

From now on, `eth*DivsOwing` no longer return 0 for this address. The function doesn't touch the checkpoints, so the
rise caused by the deposit's own fee is still open. This isn't special to new members: an address that is already on
the list skips this function, and its next settlement pays the same rise on its new, larger contribution.

### 4. The bug: the ETH fallback settles → distributes → adds the stake

```solidity
function () payable public {
    address sender = msg.sender;
    uint codeLength;
    assembly { codeLength := extcodesize(sender) }
    require(codeLength == 0);                 // ← "no contracts" — bypassed during construction

    uint weiAmount = msg.value;

    updateAccount(sender);                    // (a) settle: sets last*DivPoints = PRE-deposit totals

    require(weiAmount > 0);
    uint _89percent = weiAmount.mul(89).div(100);
    uint _6percent  = weiAmount.mul(6).div(100);
    uint _4percent  = weiAmount.mul(4).div(100);
    uint _1percent  = weiAmount.mul(1).div(100);

    distributeEth(_6percent, _4percent);      // (b) BUMPS total*EthDivPoints higher
    owner.transfer(_1percent);

    contributionsEth[sender] = contributionsEth[sender].add(_89percent);   // (c) stake grows AFTER the rise
    if (indexes[sender]>0) { _totalWei = _totalWei.add(_89percent); }

    if (contributionsToken[sender]>0) addToList(sender);
}
```
([NovaBox.sol:272-318](sources/NovaBox_bc4191/NovaBox.sol#L272-L318))

The checkpoint in (a) is from before the rise in (b), and the stake grows in (c). So the next settlement multiplies
the **new** stake by a rise that was calculated with the **old** total. If (a) ran after (b), the checkpoint would
already include the rise, and nothing would be owed.

### 5. `withdrawEth` pays the dividend

```solidity
function withdrawEth(uint amount) public {
    address sender = msg.sender;
    require(amount>0 && contributionsEth[sender] >= amount);

    updateAccount(sender);                    // ← pays the new stake for its own fee
    ...
    sender.transfer(_89percent);              // ← returns 89% of principal too
    distributeEth(_6percent, _4percent);
    owner.transfer(_1percent);
}
```
([NovaBox.sol:321-349](sources/NovaBox_bc4191/NovaBox.sol#L321-L349))

By the time `withdrawEth` calls `updateAccount`, the attacker is on the list with a stake of 380.475 ETH and a
checkpoint from before their own fee. The contract transfers 145.82 ETH, more than twice the ETH it held before the
attack. It can pay this only because the attacker's own deposit is in the contract, too.

---

## Root cause — why it was possible

The cause is one wrong order. The second point only made it possible to use a flash loan:

1. **The checkpoint is saved before the deposit's own fee is distributed.** In a points-based dividend system, a
   stake may only earn from fees that were divided by a total that includes this stake. NovaBox saves the
   depositor's checkpoint, raises `total4EthDivPoints` by `17.1 ETH / 44.62 ETH`, and then adds 380.475 ETH to the
   depositor's stake. The next `updateAccount` pays the full stake for this rise: 380.475 × 17.1 / 44.62 = 145.82 ETH.
   The payout isn't an old dividend that somebody else had earned. It is created by the deposit itself, and the larger
   the deposit is compared to `_totalWei`, the more it exceeds the fee. New and existing members are affected in the
   same way.

2. **The `extcodesize` check doesn't stop contracts (not the cause).** The fallback blocks contract
   depositors with `require(extcodesize(msg.sender) == 0)`
   ([NovaBox.sol:278-283](sources/NovaBox_bc4191/NovaBox.sol#L278-L283)). During its own construction a
   contract has **no deployed runtime code**, so `extcodesize` returns 0 — the classic 0.4.x EOA-detection
   anti-pattern. The attacker performs `depositTokens` + ETH deposit + `withdrawEth` entirely from inside
   `NovaConstructorHelper`'s constructor ([NovaBox_exp.sol:199-217](test/NovaBox_exp.sol#L199-L217)), so
   the guard never trips even though the caller is a contract. The payout would be just as wrong for a normal wallet
   with 427.5 ETH of its own.

The dual-asset eligibility rule and the 11% fee are not protections against this — they are the very
mechanism being abused. The attacker satisfies "both ETH and NOVA" with a 0.001 NOVA dust deposit and a
flash-loaned 427.5 ETH deposit, and exits immediately with the dividend from their own fee.

---

## Preconditions

- **A small `_totalWei` compared to the deposit.** The dividend is `deposit × 89% × deposit × 4% / _totalWei`. With only
  ~44.62 ETH in the total ([output.txt:1693](output.txt)), a deposit of 427.5 ETH is paid far more than its fees.
  Old dividends aren't needed.
- **Enough ETH in the contract.** The payout comes from the ETH of the other members (65.11 ETH) and from the
  attacker's own deposit, which is still in the contract.
- **Both assets contributed in one flow.** The attacker must hold `contributionsToken > 0` *and*
  `contributionsEth > 0` so that `addToList` fires (token deposit first via `depositTokens`, then the ETH
  fallback). 0.001 NOVA suffices ([output.txt:1596](output.txt)).
- **For the flash loan: a way to deposit ETH as a contract.** The `extcodesize == 0` guard doesn't see a contract that
  acts from its constructor. A wallet with its own ETH doesn't need this.
- **Working capital in ETH to size the deposit.** Peak outlay was 427.5 ETH, fully recovered
  intra-transaction, hence **flash-loanable**. The PoC borrows it from the Aave V3 Pool via
  `flashLoanSimple` ([NovaBox_exp.sol:158-159](test/NovaBox_exp.sol#L158-L159),
  [output.txt:1613](output.txt)) and repays principal + 0.05% premium.

---

## Attack walkthrough (with on-chain numbers from the trace)

All figures are taken directly from the trace in [output.txt](output.txt). Amounts are raw 18-decimal
wei with human approximations in parentheses. The "NovaBox state" column tracks the attacker's position
and the dividend payout.

| # | Step | Amount (raw wei) | NovaBox state / effect |
|---|------|-----------------:|------------------------|
| 0 | **Seed NOVA** — `deal` 1e15 NOVA to the root attack contract, later forwarded to the helper | `1000000000000000` (~0.001 NOVA) [output.txt:1596](output.txt) | Satisfies the "must hold NOVA" half of the dual-asset rule. |
| 1 | **Aave V3 flash loan** of WETH to the receiver | `427500000000000000000` (427.5 WETH) [output.txt:1613](output.txt); premium `213750000000000000` (0.21375) [output.txt:1634](output.txt) | Working capital; must repay 427.71375 WETH. |
| 2 | **Unwrap** WETH → ETH inside the receiver, then deploy `NovaConstructorHelper{value: 427.5 ETH}` | `427500000000000000000` (427.5 ETH) [output.txt:1635](output.txt) | All NovaBox calls now run from a constructor ⇒ `extcodesize(helper)==0`. |
| 3 | **`depositTokens(helper, 0)`** — settle (no divs, helper not listed), pull 1e15 NOVA, distribute its fee, airdrop 1% | NOVA in `1000000000000000` (1e15) [output.txt:1664](output.txt); 1% airdrop `10000000000000` (1e13) [output.txt:1671](output.txt) | `DividendsTransferred(helper, 0, 0)` [output.txt:1661](output.txt); helper now has `contributionsToken>0` but is **not** yet listed (no ETH yet). |
| 4 | **ETH deposit via fallback** `{value: 427.5 ETH}` — `updateAccount` (checkpoint = totals before the deposit), `distributeEth` raises `total*EthDivPoints` by the deposit's own fee, 1% to owner, then the stake is added and `addToList(helper)` runs | deposit `427500000000000000000` (427.5); owner 1% `4275000000000000000` (4.275) [output.txt:1689](output.txt) | `DividendsTransferred(helper, 0, 0)` [output.txt:1688](output.txt); `lastIndex` 133→134 (slot 6) [output.txt:1692](output.txt); the helper has a stake of 380.475 ETH and a checkpoint from **before its own fee**. |
| 5 | **Read credited ETH** — `contributionsEth(helper)` | `380475000000000000000` (380.475 = 89% of 427.5) [output.txt:1704-1705](output.txt) | The withdrawable principal. |
| 6 | **`withdrawEth(380.475 ETH)`** — `updateAccount` now pays the **dividend from the helper's own fee**, then returns 89% principal, distributes the withdraw fee, 1% to owner | dividend `145820044338375078272` (~145.82) [output.txt:1709](output.txt); principal back `338622750000000000000` (~338.62 = 89% of 380.475) [output.txt:1710](output.txt); owner 1% `3804750000000000000` (~3.80) [output.txt:1712](output.txt) | `DividendsTransferred(helper, 145820044338375078272, 0)` [output.txt:1709](output.txt). |
| 7 | **Return ETH to receiver**, the receiver forwards everything to the root | receiver `receive{value: 484442794338375078272}` (~484.44 = 145.82 + 338.62) [output.txt:1727](output.txt) | Helper self-destructs at end of constructor; ETH consolidated. |
| 8 | **Repay Aave** — wrap 427.71375 WETH and approve the pool | `427713750000000000000` (427.71375) [output.txt:1730-1731](output.txt) | Principal 427.5 + premium 0.21375. |
| 9 | **Forward profit to attacker EOA** | `56729621359923131444` (~56.73) [output.txt:1771](output.txt) | `assertGt(profit, 50 ETH)` passes [output.txt:1775](output.txt). |

The money is taken in one event, the **145.82 ETH dividend** in step 6. The fees of the deposit and the withdrawal
cost the helper 427.5 − 338.62 = 88.88 ETH, and the flash loan costs 0.21 ETH. The rest, 56.73 ETH, belonged to the
other members.

### Profit / loss accounting (ETH, raw wei)

| Item | Amount (wei) | ~Human |
|---|---:|---:|
| Flash-loaned in (Aave) | 427,500,000,000,000,000,000 | 427.5 |
| ETH deposited into NovaBox (fallback) | −427,500,000,000,000,000,000 | −427.5 |
| Principal returned by `withdrawEth` (89% of 380.475) | +338,622,750,000,000,000,000 | +338.62275 |
| **Dividend paid by `updateAccount`** | **+145,820,044,338,375,078,272** | **+145.820044** |
| Owner 1% on the 427.5 ETH deposit | −4,275,000,000,000,000,000 | −4.275 |
| Owner 1% on the 380.475 ETH withdraw | −3,804,750,000,000,000,000 | −3.80475 |
| Flash-loan repayment (427.5 + 0.21375 premium) | −427,713,750,000,000,000,000 | −427.71375 |
| **Net profit (asserted in PoC)** | **56,729,621,359,923,131,444** | **~56.729621** |

The receiver consolidated `484.442794338375078272` ETH ([output.txt:1727](output.txt)) = principal
338.62275 + dividend 145.820044338375078272. After repaying 427.71375 WETH and minor wrapping
arithmetic, the attacker EOA receives `56,729,621,359,923,131,444` wei
([output.txt:1771](output.txt), [output.txt:1540](output.txt)) — the dividend minus the deposit and withdrawal
fees and the flash-loan premium.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as "Attacker EOA"
    participant R as "Root / Receiver"
    participant FL as "Aave V3 Pool"
    participant H as "NovaConstructorHelper<br/>(in constructor: extcodesize=0)"
    participant B as "NovaBox"
    participant N as "NOVA token"

    A->>R: new Root + run()
    R->>FL: flashLoanSimple(WETH, 427.5)
    FL-->>R: 427.5 WETH (repay 427.71375)

    rect rgb(255,243,224)
    Note over R,H: unwrap WETH, deploy helper with 427.5 ETH
    R->>H: new NovaConstructorHelper{value: 427.5 ETH}
    end

    rect rgb(227,242,253)
    Note over H,B: enter as a dual-asset depositor
    H->>N: pull 0.001 NOVA, approve NovaBox
    H->>B: depositTokens(helper, 0)
    Note over B: helper has NOVA, NOT yet listed
    H->>B: fallback{value: 427.5 ETH}
    B->>B: updateAccount (checkpoint = totals BEFORE the deposit)
    B->>B: distributeEth (own fee raises the accumulator)
    B->>B: add 380.475 ETH stake, addToList(helper)
    Note over B: new stake, but checkpoint from before its own fee
    end

    rect rgb(255,235,238)
    Note over H,B: collect the dividend
    H->>B: withdrawEth(380.475 ETH)
    B->>H: transfer 145.82 ETH (dividend from its own fee) ⚠️
    B->>H: transfer 338.62 ETH (89% principal)
    Note over B: DividendsTransferred(helper, 145.82, 0)
    end

    H->>R: forward 484.44 ETH
    R->>FL: repay 427.71375 WETH
    R->>A: forward 56.73 ETH profit
```

### NovaBox state evolution

```mermaid
flowchart TD
    S0["Stage 0 - Pre-attack<br/>_totalWei ~44.62 ETH | lastIndex 133<br/>contract holds ~65.11 ETH"]
    S1["Stage 1 - depositTokens<br/>helper: NOVA 0.001, ETH 0<br/>NOT listed (needs both assets)"]
    S2["Stage 2 - fallback deposit 427.5 ETH<br/>updateAccount saves the checkpoint<br/>distributeEth then raises the accumulators"]
    S3["Stage 3 - stake added, addToList(helper)<br/>stake 380.475 ETH, lastIndex 133->134<br/>checkpoint is from before its own fee"]
    S4["Stage 4 - withdrawEth<br/>updateAccount pays 145.82 ETH dividend<br/>+ 338.62 ETH principal back"]

    S0 -->|"pull 0.001 NOVA"| S1
    S1 -->|"deposit 427.5 ETH"| S2
    S2 -->|"stake grows after the rise"| S3
    S3 -->|"settle on withdraw"| S4

    style S3 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style S4 fill:#c8e6c9,stroke:#2e7d32
```

### The flaw inside the deposit flow

```mermaid
flowchart TD
    Start(["fallback() — payable, contracts blocked by extcodesize==0"]) --> Code{"extcodesize(msg.sender) == 0?"}
    Code -- "no (deployed contract)" --> Rev["revert"]
    Code -- "YES (EOA OR in-constructor) " --> Upd["updateAccount(sender)"]
    Upd --> Listed{"addedToList[sender]?"}
    Listed -- "no (new member)" --> Snap["owing = 0; set last*DivPoints = CURRENT total*DivPoints<br/>(== PRE-deposit value)"]
    Listed -- "yes" --> Pay["pay owing, then set last* = total*"]
    Snap --> Dist["distributeEth: total*EthDivPoints += own fee / OLD _totalWei"]
    Pay --> Dist
    Dist --> Add["⚠️ contributionsEth[sender] += 89% of the deposit<br/>(checkpoint is still from before the fee)"]
    Add --> Join["addToList(sender), if not listed yet"]
    Join --> Broken(["next settlement: the whole NEW stake is paid<br/>for the rise from its OWN fee"])

    style Snap fill:#fff3e0,stroke:#ef6c00
    style Add fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Broken fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

### Why the payout is wrong: checkpoint vs. accumulator

```mermaid
flowchart LR
    subgraph Before["At updateAccount (pre-deposit)"]
        B["last4Eth[helper] = T0<br/>last6Eth[helper] = U0<br/>stake = 0"]
    end
    subgraph After["After distributeEth + new stake"]
        Aa["total4Eth = T1 > T0<br/>total6Eth = U1 > U0<br/>checkpoint still T0/U0<br/>stake = 380.475 ETH"]
    end
    Before -->|"427.5 ETH deposit fee<br/>over thin _totalWei"| After
    Aa -->|"withdrawEth -> updateAccount<br/>owed = 380.475 x 17.1 / 44.62"| Drain(["145.82 ETH paid out<br/>(own fee was only 17.1 ETH)"])

    style Aa fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Drain fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each magic number

- **`flashAmount = 427.5 ether`** ([NovaBox_exp.sol:97](test/NovaBox_exp.sol#L97), borrowed at
  [output.txt:1613](output.txt)): the size of the ETH deposit. It is chosen large relative to the thin
  pre-existing `_totalWei` (~44.62 ETH) so that the attacker's `contributionsEth` (89% = 380.475 ETH)
  is far larger than the existing base. The dividend grows with the square of the deposit. The Aave
  premium is 0.05% → `0.21375 ETH` ([output.txt:1634](output.txt)), repaid as part of 427.71375 WETH.
- **`sameBlockNovaSeed = 0.001 ether` (1e15 NOVA)** ([NovaBox_exp.sol:96](test/NovaBox_exp.sol#L96),
  [output.txt:1596](output.txt)): the minimum NOVA needed to satisfy the dual-asset rule so `addToList`
  fires. It is a dust amount because the NOVA leg's *size* is irrelevant to the ETH dividend — only the
  fact that the helper holds NOVA (so `contributionsToken[helper] > 0`) matters, and the
  `contributionsToken`-weighted 6% ETH leg pays on top.
- **`expectedMinimumProfit = 50 ether`** ([NovaBox_exp.sol:98](test/NovaBox_exp.sol#L98)): a sanity floor
  for the assertion `assertGt(profit, 50 ether)` ([output.txt:1775](output.txt)); the realised profit is
  ~56.73 ETH.
- **`randomTicket = 0` in `depositTokens(helper, 0)`** ([NovaBox_exp.sol:206](test/NovaBox_exp.sol#L206)):
  the airdrop ticket is cosmetic (emitted in the `AirDrop` event, [output.txt:1677](output.txt)); the
  attack does not depend on it. `randomAddr = address(this)` simply routes the 1% NOVA airdrop back to
  the helper.
- **The 89 / 6 / 4 / 1 split**: the contract's fixed fee policy. 89% of each deposit is credited as the
  user's contribution; the 6%+4% legs feed the dividend accumulators (the lever the attack pulls); the
  1% goes to `owner`. The attacker pays the 1% legs twice (deposit + withdraw) as the only real cost
  besides the flash-loan premium.

---

## Remediation

1. **Save the checkpoint after the deposit's own fee is distributed.** In the fallback and in `depositTokens`, call
   `updateAccount(sender)` after `distributeEth` / `distributeTokens` and before the contribution grows. The new stake
   then starts at a total that already includes its own fee.
2. **Do this for every deposit, not only for new members.** Setting the checkpoints only in `addToList` isn't enough:
   an address that is already on the list can make a second, large deposit and is paid the same dividend.
3. **Test the round trip.** A deposit followed by a withdrawal in the same transaction must never return more than was
   paid in, for new and for existing members.
4. **Stop using `extcodesize == 0` to mean "EOA".** It returns 0 during a contract's constructor (and is
   trivially side-steppable). If contract participation must be blocked, do so by an explicit allowlist or
   by accepting that any "is-EOA" check is advisory; never make accounting safety depend on it.
5. **Cap or rate-limit single-deposit dividend exposure.** A deposit that is large relative to
   `_totalWei`/`_totalTokens` produces an outsized accumulator jump. Bound the per-deposit accumulator
   delta or require a minimum holding period before dividends become claimable, so a deposit-then-withdraw
   in a single transaction can't return a profit.

---

## Fix

**Settle a depositor's dividends after its deposit's fee is distributed.** The ETH fallback and
`depositTokens()` now call `updateAccount(sender)` after `distributeEth()` / `distributeTokens()`
instead of before. These are remediation items 1 and 2 above: the change applies to every depositor (new or
already on the list) and to both deposit paths. Nothing else changes: no storage layout change, no interface
change, and the `extcodesize` check is left as it is.

```diff
     uint weiAmount = msg.value;
     
 
-    updateAccount(sender);
+    // dividends are settled below, after this deposit's fee is distributed
 
     // number of ether sent must be greater than 0
     require(weiAmount > 0);
@@
       _6percent, // to nova investors
       _4percent  // to eth investors
     ); 
+    updateAccount(sender); // settle after distributeEth: the checkpoint includes this deposit's own fee
     //1% goes to REX Investors
     owner.transfer(_1percent);
@@
   function depositTokens(address randomAddr, uint randomTicket) public {
-    updateAccount(msg.sender);
+    // dividends are settled below, after this deposit's fee is distributed
     
@@
       _6percent, // to nova investors
       _4percent  // to eth investors
       );
+    updateAccount(msg.sender); // settle after distributeTokens: the checkpoint includes this deposit's own fee
     tokenReward.transfer(randomAddr, _1percent);
```

**Why it stops the exploit.** In the original code every deposit ran in this order: `updateAccount(sender)`
saved the depositor's four `last*DivPoints` checkpoints at the current totals, then `distributeEth()`
raised `total4EthDivPoints` by the deposit's own 4% fee divided by the old `_totalWei`, and only then did
`contributionsEth[sender]` grow by 89% of the deposit. The next settlement therefore paid the whole new
contribution on a fee that had been spread over a base that did not include it. For the helper that is
380.475 ETH x 17.1 ETH / ~44.62 ETH = 145.82 ETH, paid out by the `updateAccount()` inside `withdrawEth()`.
This does not depend on the depositor being new: an address that is already on the list (for example
after a dust deposit) is paid the same jump on its large deposit. With the patch, `updateAccount()` runs
after the fee is distributed, so the checkpoint already includes the jump and the withdrawal settles 0.
The helper gets back only 89% of its credit (338.62275 ETH), the receiver cannot wrap the 427.71375 ETH it
owes Aave (`WETH.deposit` runs out of funds), and the whole transaction reverts. NovaBox keeps its
65.11 ETH. A depositor that was already listed still receives its normal share of its own deposit's fee
on the contribution it held before the deposit (that contribution was part of the base the fee was
divided by). The constructor still gets past the `extcodesize` check; that check was never what made
the payout wrong, since an EOA with the same ETH could do the same.

**Provenance.** Reports of the incident, citing F12's analysis
([Crypto Times](https://www.cryptotimes.io/2026/06/10/novabox-loses-nearly-99-86-eth-reward-pool-in-flash-loan-exploit/)),
put the cause in how NovaBox computed dividends around deposits and withdrawals, plus the
constructor bypass of its contract check. NovaBox is a 2018 contract and no fix or redeploy was
published, so the code change is ours. Resetting the checkpoints only
when `addToList()` lists an address for the first time wouldn't be enough, because it leaves the variant with an
already listed address open.

**Verified with Foundry.** The patched source ([patch/src/NovaBox.sol](patch/src/NovaBox.sol)) is
compiled with the on-chain contract's exact compiler settings (solc 0.4.25, optimizer 200 runs) and
etched over the live `NovaBox` at the fork block
([patch/runtime/](patch/runtime/0xbc4191167d4b0251cab5201a527daa8a7d3846b0.hex)).
[test/NovaBox_patch.sol](test/NovaBox_patch.sol) runs the PoC's own attack contracts against both
versions (the root contract is deployed with CREATE2, because the fork state already has code at the
test contract's first CREATE address):

```bash
_shared/run_poc.sh 2026-06-NovaBox_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsDividendPot` (control, original code) | PASS: attacker profit 56.729044 ETH; NovaBox 65.112961 → 0.090417 ETH |
| `test_vulnerable_existingMemberLargeDepositProfits` (control, original code) | PASS: an EOA listed by a 0.01 ETH deposit deposits 427.5 ETH and gets 484.425044 ETH back at once |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts; NovaBox keeps 65.112961 ETH, attacker balance and investor list unchanged |
| `test_patched_existingMemberLargeDepositNoProfit` (same round trip by a listed member, patched code) | PASS: gets back 338.634081 ETH of the 427.5 ETH (89% of its credit plus a dust-sized dividend) |
| `test_patched_newMemberOwesNoBacklog` (functionality) | PASS: an EOA that deposits 0.001 NOVA and 427.5 ETH is listed with checkpoints equal to the totals, is owed 0, and withdraws 338.62275 ETH (89% of its credit) |
| `test_patched_memberStillEarnsLaterDividends` (functionality) | PASS: a member still earns 0.068116 ETH from a later 10 ETH deposit by another user, paid with its withdrawal |

The PoC's own `testExploit` fails in this fork state with `CreateCollision` (with or without the patch
test), which is why the patch test deploys the attack with CREATE2.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops in the ETH fallback at the moved
`updateAccount(sender)`, right after `distributeEth()` has raised the totals with the helper's fee.

---

## How to reproduce

The PoC runs **offline** against the bundled fork state (`anvil_state.json`); no public archive RPC is
required. `vm.createSelectFork("http://127.0.0.1:8545", 25_281_767)`
([NovaBox_exp.sol:83](test/NovaBox_exp.sol#L83)) points at the local anvil instance the shared harness
spins up from that state file.

```bash
_shared/run_poc.sh 2026-06-NovaBox_exp --mt testExploit -vvvvv
```

- The fork pins to Ethereum mainnet block **25,281,767**; the harness serves historical state from
  `anvil_state.json` on `127.0.0.1:8545`, so no third-party RPC is contacted.
- `foundry.toml` sets `evm_version = 'cancun'`. The vulnerable contracts are Solidity v0.4.25 but are
  forked as already-deployed bytecode; the PoC harness compiles with a modern Solc (0.8.34,
  [output.txt:1](output.txt)).
- Result: `[PASS] testExploit()` with `ETH profit after Aave repayment: 56.729621359923131444`.

Expected tail:

```
Ran 1 test for test/NovaBox_exp.sol:ContractTest
[PASS] testExploit() (gas: 3253826)
Logs:
  Attacker Before exploit ETH Balance: 0.000000000000000000
  ETH profit after Aave repayment: 56.729621359923131444
  Attacker After exploit ETH Balance: 56.729621359923131444

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 14.68s (13.04s CPU time)
```

---

*Reference: DefimonAlerts — https://x.com/DefimonAlerts/status/2064616360466919793 (NovaBox, Ethereum mainnet, 56.73 ETH).*
