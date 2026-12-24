# DxSale Liquidity-Locker Exploit — `unlockToken()` Ignores the Unlock Date and Pays the Same Lock Again and Again (~$7.3M)

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/missing-state-update · vuln/logic/incorrect-accounting

> **Reproduction:** the PoC runs in the isolated Foundry project at [this project folder](.) and replays five real
> withdrawals from the attack. Full verbose trace: [output.txt](output.txt). Verified vulnerable source:
> [contracts_DxLock_LP.sol](sources/DxLockLPDep_Eb3a9C/contracts_DxLock_LP.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~**$7.3M** across **1,400+** locked LP positions (per public post-mortems). The transaction replayed here takes 64.364 Cake-LP, of which 51.491 belonged to other users |
| **Vulnerable contract** | `DxLockLPDep`, DxSale's legacy LP locker — [`0xEb3a9C56d963b971d320f889bE2fb8B59853e449`](https://bscscan.com/address/0xEb3a9C56d963b971d320f889bE2fb8B59853e449#code) |
| **Victims** | Everyone with LP tokens in the locker. In this replay, holders of the `Cake-LP` pair [`0x88DA6Bc38D5BFEF6e332F87E06a310a9e5f768E2`](https://bscscan.com/address/0x88DA6Bc38D5BFEF6e332F87E06a310a9e5f768E2) |
| **Attacker EOA** | [`0xC4574DDEF299e7E563971e200433e592EeaaFA69`](https://bscscan.com/address/0xC4574DDEF299e7E563971e200433e592EeaaFA69) |
| **Attacker contract** | [`0x74ad1ef17fbb3e494c31c72f7ec730a27fef0310`](https://bscscan.com/address/0x74ad1ef17fbb3e494c31c72f7ec730a27fef0310) (unverified; the EOA ran its code through EIP-7702) |
| **Attack tx (replayed here)** | [`0xb107f19af1a8ff90d19cbb40d935f8be5d79f5fb9b497824e4ed28b9e7555fe9`](https://bscscan.com/tx/0xb107f19af1a8ff90d19cbb40d935f8be5d79f5fb9b497824e4ed28b9e7555fe9) — five withdrawals of one lock |
| **Setup tx** | [`0xe211904a8a40f653acd64ffc33a42429ef571c1e2da16976d07ac0f9a0bcc9c1`](https://bscscan.com/tx/0xe211904a8a40f653acd64ffc33a42429ef571c1e2da16976d07ac0f9a0bcc9c1) — creates that lock (block 100,806,731) |
| **Chain / block / date** | BSC / `100,812,090` / **May 27–28, 2026** |
| **Compiler** | Solidity `v0.6.12+commit.27d51765`, optimizer enabled (200 runs) |
| **Bug class** | A withdrawal function that checks the unlock date with an `if` instead of a `require`, and never closes the lock it pays |

Post-mortems: [BlockSec](https://blocksec.com/blog/web3-security-dxsale-squidrouter-more) · [crypto.news](https://crypto.news/dxsale-exploit-drains-7-3m-in-bnb-through-hidden-contract-backdoor/) · [@Tahax1](https://x.com/Tahax1/status/1928169316736651568) · [@CoinsultAudits](https://x.com/CoinsultAudits/status/1928203831996297670)

---

## TL;DR

DxSale held projects' liquidity tokens and promised to keep them locked until a chosen date. The withdrawal function looked at that date but didn't stop early withdrawals, and it didn't mark a lock as paid either. So anyone could lock some tokens, withdraw them at once, and withdraw the same amount again and again. The extra payments came from other users' locked tokens.

1. The attacker locks 12.873 Cake-LP, a normal deposit that anyone can make. Its unlock date is in 2036.
2. They call [`unlockToken(0)`](sources/DxLockLPDep_Eb3a9C/contracts_DxLock_LP.sol#L164-L182). The date is
   10 years away, but the function only uses it to decide whether to mark the lock as closed. It pays anyway.
3. The lock still says "locked, 12.873 Cake-LP", so they call `unlockToken(0)` four more times and get paid each time
   ([output.txt:1597-1658](output.txt)).
4. They leave with **64.364 Cake-LP** after depositing 12.873. The other **51.491** belonged to other people.

The attacker repeated this for many pairs, for a total of about $7.3M.

---

## Background — what the DxSale locker does

New token projects often promise not to remove their liquidity. To prove it, they send their PancakeSwap LP tokens to a
locker contract with an unlock date. Holders can then check that the liquidity can't leave before that date.

Each lock is a record ([contracts_DxLock_LP.sol:119-132](sources/DxLockLPDep_Eb3a9C/contracts_DxLock_LP.sol#L119-L132)):

```solidity
struct DxLockerLP{
    bool exists;
    bool locked;
    string logo;
    uint256 lockedAmount;
    uint256 lockedTime;   // unlock timestamp
    uint256 startTime;
    address lpAddress;
}

mapping (address => mapping (uint256 => DxLockerLP)) public DXLOCKERLP;
```

The contract keeps all LP tokens of the same pair **in one balance**. The records are the only thing that says who owns
which part. If a record is wrong, one user can be paid with another user's tokens.

State before the replayed transaction, from the [trace](output.txt):

| | Value |
|---|---|
| Cake-LP held by the locker, for all users | 22,225.61 |
| Attacker's lock #0 | 12.872812929106341247 Cake-LP |
| Unlock date of that lock | `2095279047`, in May 2036 |
| Current time | `1779921464`, in May 2026 |

---

## The vulnerable code

```solidity
function unlockToken(uint256 userLockerNumber) public {

    require(DXLOCKERLP[msg.sender][userLockerNumber].exists, "err: LockDep - user doesnt have a locker!");
    require(DXLOCKERLP[msg.sender][userLockerNumber].locked, "err: LockDep - user's tokens are not locked!");

    uint256 payoutAmount = DXLOCKERLP[msg.sender][userLockerNumber].lockedAmount;

    require(payoutAmount > 0, "err: LockDep - must have atleast 1 payout vested!");

    if(block.timestamp > DXLOCKERLP[msg.sender][userLockerNumber].lockedTime){   // ⚠️ `if`, not `require`
    DXLOCKERLP[msg.sender][userLockerNumber].locked = false;                     // ⚠️ skipped before the date
    }

  require(IERC20(DXLOCKERLP[msg.sender][userLockerNumber].lpAddress).balanceOf(address(this)) >= payoutAmount, "err: Locker - no more tokens left to refund");

  require(IERC20(DXLOCKERLP[msg.sender][userLockerNumber].lpAddress).transfer(msg.sender,payoutAmount), "err: Locker - Token refund to creator failed!");

 emit onUnlock(msg.sender,DXLOCKERLP[msg.sender][userLockerNumber].lpAddress,payoutAmount,block.timestamp);
}
```
([contracts_DxLock_LP.sol:164-182](sources/DxLockLPDep_Eb3a9C/contracts_DxLock_LP.sol#L164-L182))

Line by line, for a lock that has **not** expired:

- `exists` and `locked` are true, so both checks pass.
- The `if` is false. The function skips `locked = false` and continues.
- The balance check looks at the tokens of **all** users. It passes while anyone's tokens are left.
- The transfer pays the full amount.
- The record hasn't changed, so the next call does exactly the same.

A lock that **has** expired is handled correctly by accident: `locked` becomes false, and a second call fails.

---

## Root cause — why it was possible

`unlockToken()` has three defects, and the attack needs all of them:

1. **The unlock date isn't enforced.** An early withdrawal should fail. Here the date only decides whether the record is
   updated.
2. **The record isn't closed after payment.** `lockedAmount` is never set to 0, and `locked` stays true for any lock
   that hasn't expired.
3. **The last check covers the shared balance, not the user's share.** It can't notice that this user was already paid.

The first defect alone breaks the promise the locker makes: a project could remove its "locked" liquidity at any time.
Together with the second, it lets one user take everyone's tokens.

### What about the contract's owner?

Early reports blamed a stolen or resold owner key. The ownership of this locker did pass through about 89 wallets in
269 days before it reached the attacker, and the owner had set the locking fee to an absurd `1e33`. **But the theft
didn't need the owner.** `unlockToken()` is public and has no owner check, and no owner function in this contract can
move LP tokens. BlockSec reaches the same conclusion.

The fee did have one effect. While `lockFees` stood at `1e33` wei, other people could not pay for a new lock, so they
could not make one to copy the attack.

---

## Preconditions

- The attacker has a lock of any size for the pair they want to drain. They get it by depositing LP tokens.
- That lock hasn't expired. After its date, it pays once and closes.
- The locker holds other users' tokens of the same pair.
- No owner rights, flash loan or price manipulation are needed.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Paid to attacker (total) | Left in the locker | Source |
|---|------|---:|---:|---|
| 0 | The attacker already has lock #0: 12.873 Cake-LP until 2036 | 0 | 22,225.610 | setup tx |
| 1 | `unlockToken(0)`: their own deposit comes back, 10 years early | 12.873 | 22,212.737 | [output.txt:1597](output.txt) |
| 2 | `unlockToken(0)` again: **other users' tokens** | 25.746 | 22,199.865 | [output.txt:1610](output.txt) |
| 3 | again | 38.618 | 22,186.992 | [output.txt:1623](output.txt) |
| 4 | again | 51.491 | 22,174.119 | [output.txt:1636](output.txt) |
| 5 | again | **64.364** | 22,161.246 | [output.txt:1649](output.txt) |

All five calls emit the same `onUnlock` event with the same amount. Nothing in the contract limits the number of calls
except the tokens left. At this size, the whole Cake-LP balance could be taken in about 1,726 calls, or in far fewer with a
larger first deposit.

### Profit / loss accounting

| | Cake-LP |
|---|---:|
| Withdrawn in 5 calls | 64.364064645531706235 |
| The attacker's own deposit | 12.872812929106341247 |
| **Taken from other users** | **51.491251716425364988** |

In the full campaign, the attacker turned LP tokens from 1,400+ positions into about $7.3M of BNB, according to the
public post-mortems. They used an EIP-7702 transaction type so that their own address could run a contract's code and
make many calls at once. That made the attack faster, but it isn't part of the bug.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant L as DxSale locker
    participant T as Cake-LP token

    A->>L: createLocker(12.873 Cake-LP, unlock in 2036)
    Note over L: holds 22,225.61 Cake-LP<br/>for all users of this pair

    rect rgb(255,243,224)
    A->>L: unlockToken(0)
    Note over L: date is 2036, but the code continues
    L->>T: transfer 12.873
    T-->>A: 12.873 Cake-LP (their own)
    end

    rect rgb(255,235,238)
    loop 4 more times
        A->>L: unlockToken(0)
        Note over L: the record still says "locked, 12.873"
        L->>T: transfer 12.873
        T-->>A: 12.873 Cake-LP (from other users)
    end
    end

    Note over A: 64.364 Cake-LP for a deposit of 12.873
```

### The flaw inside `unlockToken`

```mermaid
flowchart TD
    Start(["unlockToken(id)"]) --> L{"locked == true?"}
    L -- "no" --> Rev(["revert"])
    L -- "yes" --> D{"unlock date passed?"}
    D -- "yes" --> Close["locked = false"]
    D -- "no" --> Skip["⚠️ nothing happens<br/>the lock stays open"]
    Close --> Pay["pay lockedAmount<br/>from the shared balance"]
    Skip --> Pay
    Pay --> Again{"was the lock closed?"}
    Again -- "yes" --> Done(["paid once"])
    Again -- "no" --> Start

    style Skip fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Pay fill:#fff3e0,stroke:#ef6c00
```

---

## Why each magic number

- **5 calls:** the number of `onUnlock` events in the real transaction. More calls would also have worked.
- **12.872812929106341247 Cake-LP:** what the attacker deposited in the setup transaction. It is also the size of every
  payment.
- **Lock #0:** the attacker's first lock. `unlockToken` takes the lock's number in the caller's own list.
- **Fork block 100,812,089:** the block before the real transaction, when the attacker's lock already existed.

---

## Remediation

1. **Stop early withdrawals with `require`.** An `if` around a state change is not a check. If the condition must hold,
   the function must revert when it doesn't.
2. **Close the lock before paying.** Set `locked = false` and `lockedAmount = 0` on every successful withdrawal, then
   transfer.
3. **Track the total owed for each token.** If the contract checked that its balance always covers the sum of the open
   locks, the second call would have failed.
4. **Test the refusals.** Two short tests would have caught this: withdrawing before the date must fail, and withdrawing
   twice must fail.
5. **Limit what the owner can do.** It wasn't the cause here, but a locker's fee should have an upper bound, and its
   ownership should not move without notice.

---

## Fix

**Enforce the timelock in unlockToken() and close the lock on withdrawal.** In `unlockToken()`,
the `if (block.timestamp > lockedTime)` check becomes a `require`, and `locked = false` and
`lockedAmount = 0` now run on every successful unlock, before the payout. Three lines change in
place. Storage layout, constructor and external interface stay the same.

```diff
         require(payoutAmount > 0, "err: LockDep - must have atleast 1 payout vested!");
 
-        if(block.timestamp > DXLOCKERLP[msg.sender][userLockerNumber].lockedTime){
+        require(block.timestamp > DXLOCKERLP[msg.sender][userLockerNumber].lockedTime, "err: LockDep - tokens are still locked!");
         DXLOCKERLP[msg.sender][userLockerNumber].locked = false;
-        }
+        DXLOCKERLP[msg.sender][userLockerNumber].lockedAmount = 0;
 
       require(IERC20(DXLOCKERLP[msg.sender][userLockerNumber].lpAddress).balanceOf(address(this)) >= payoutAmount, "err: Locker - no more tokens left to refund");
```

**Why it stops the exploit.** In the original code an unexpired lock skips only the
`locked = false` write and is then paid anyway. The record still reads `locked = true` with the
same `lockedAmount`, so the attacker calls `unlockToken(0)` five times and receives
64.364 Cake-LP from the locker's pooled balance: their own 12.873 Cake-LP deposit, plus
51.491 Cake-LP that belongs to other depositors of the pair. With the fix, an unexpired lock
cannot be withdrawn at all. The attacker's lock #0 runs until 2036 (`lockedTime` 2095279047,
`block.timestamp` 1779921464), so each of the five calls reverts with
`err: LockDep - tokens are still locked!`. The attacker receives 0 Cake-LP and the locker keeps
all 22,225.61 Cake-LP. After expiry a lock pays out once and is then closed, so the pooled-balance
check only ever releases a depositor's own deposit.

**Provenance.** [BlockSec's analysis of the incident](https://blocksec.com/blog/web3-security-dxsale-squidrouter-more)
names three defects in `unlockToken()` of this locker (`0xEb3a9C…e449`). The unlock time is
checked with an `if` instead of a `require`. The locked amount is never zeroed after the
transfer. The only balance check is against the contract's pooled balance. BlockSec also notes
that the owner-key compromise was not a prerequisite for the drain. Its recommendations are to
revert on the lock period and to zero the caller's locked amount, but it gives no code. DxSale
shipped no fix for this contract: its statement says only that v2 and later lockers are
unaffected. The code change is therefore ours, implementing the first two recommendations. Once
each lock pays exactly its own deposit, exactly once, the third defect needs no separate change.
The timelock was never enforced at all, not only on repeat calls.

**Verified with Foundry.** The patched source ([patch/src/contracts/DxLock_LP.sol](patch/src/contracts/DxLock_LP.sol))
is compiled with the on-chain contract's exact compiler settings (solc 0.6.12, optimizer 200
runs) and etched over the live locker at the fork block
([patch/runtime/](patch/runtime/0xeb3a9c56d963b971d320f889be2fb8b59853e449.hex)).
[test/DxSale_patch.sol](test/DxSale_patch.sol) runs the same five calls against both versions:

```bash
_shared/run_poc.sh 2026-05-DxSale_exp --match-path test/DxSale_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_repeatedUnlockDrainsPool` (control, original code) | PASS: the attacker receives 64.364 Cake-LP, 51.491 Cake-LP more than their own deposit, all of it from the shared pool |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: all 5 calls revert with `tokens are still locked!`. The attacker receives 0 Cake-LP; the locker keeps 22,225.61 Cake-LP; the lock record is unchanged |
| `test_patched_unlockAfterExpiryPaysOnce` (functionality) | PASS: after `lockedTime` the attacker's lock returns exactly 12.873 Cake-LP once, then reads `locked = false`, `lockedAmount = 0`. A second call reverts with `not locked!` |
| `test_patched_newLockLifecycle` (functionality) | PASS: a new 100 Cake-LP lock is created, an early unlock reverts, and the unlock after 30 days returns the 100 Cake-LP exactly once |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same five `unlockToken(0)` calls against the fixed locker. "Go to the fix" jumps to the new
`require` on line 173, where every call now stops.

---

## How to reproduce

```bash
_shared/run_poc.sh 2026-05-DxSale_exp --mt testExploit -vvvvv
```

- The PoC runs offline from the saved chain state in `anvil_state.json` (BSC, fork block 100,812,089).
- [test/DxSale_exp.sol](test/DxSale_exp.sol) calls `unlockToken(0)` five times as the attacker. It then checks that they
  received exactly five payments and that the locker lost the same amount.
- Result: `[PASS] testExploit()`.

Expected tail:

```
[PASS] testExploit() (gas: 130710)
  Attacker's lock #0 lockedAmount: 12872812929106341247
  Attacker's lock #0 unlockTime (still years in the future): 2095279047
  block.timestamp: 1779921464
  Attacker's Cake-LP balance after 5 calls: 64364064645531706235
```

---

*References: [BlockSec](https://blocksec.com/blog/web3-security-dxsale-squidrouter-more) · [crypto.news post-mortem](https://crypto.news/dxsale-exploit-drains-7-3m-in-bnb-through-hidden-contract-backdoor/) · [Coinsult Audits](https://x.com/CoinsultAudits/status/1928203831996297670) · [@Tahax1](https://x.com/Tahax1/status/1928169316736651568).*
