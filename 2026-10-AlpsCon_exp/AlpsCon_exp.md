# AlpsCon Exploit — A New Deposit in the Old Hub Earned All Past Profits of the New Hub

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/missing-state-update · vuln/access-control/broken-logic
> **Reproduction:** offline. This folder has an `anvil_state.json`, so `_shared/run_poc.sh 2026-10-AlpsCon_exp` replays it with no network. The committed trace [output.txt](output.txt) is the full run — both `testExploit()` and `testWhitelistStillTrustsHardhatAccount()` pass (2/2). Folder: [(.)](.). Verified source: [sources/AiTradeHubContract_9B210D](sources/AiTradeHubContract_9B210D) (V9), [sources/AiTradeHubContract_74F091](sources/AiTradeHubContract_74F091) (V6), [sources/SwapContract_9be357](sources/SwapContract_9be357) (whitelist).
---
## Key info
| | |
|---|---|
| **Loss** | On-chain net **152,295.3625 USDC** to the attacker EOA (header of [test/AlpsCon_exp.sol](test/AlpsCon_exp.sol)). The standalone reconstruction asserts **129,775.607409916739393535 USDC**. The difference, about **22,519.75 USDC**, is the V7/V8 balance the real `claimServiceResults` pushed straight to the EOA and that a standalone claim does not replay. The reconstructed profit **is** logged in [output.txt:360](output.txt) (`Attacker USDC gain: 129775607409916739393535`); only the 22,519.75 USDC V7/V8 cascade is absent |
| **Vulnerable contract** | V9 hub `AiTradeHubContract` [`0x9B210Da482217afC24074e57f6F8337fe07F0124`](https://bscscan.com/address/0x9B210Da482217afC24074e57f6F8337fe07F0124). Deposit hub V6 [`0x74F091a719FdD47A95f378C7fb5C3D18a4582405`](https://bscscan.com/address/0x74F091a719FdD47A95f378C7fb5C3D18a4582405). Whitelist `SwapContract` [`0x9be357BD175ba6b40Ac20177B237Ec6641e98851`](https://bscscan.com/address/0x9be357BD175ba6b40Ac20177B237Ec6641e98851) |
| **Attacker EOA** | [`0x3d9DF7D20D8296286383ffe475aA7b9e548946b2`](https://bscscan.com/address/0x3d9DF7D20D8296286383ffe475aA7b9e548946b2) |
| **Delegated account** | Hardhat/Anvil account #0 [`0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266`](https://bscscan.com/address/0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266). On-chain exploit implementation [`0xbe5d79b429308f6be75898dd31c5f3c0bd4ed13d`](https://bscscan.com/address/0xbe5d79b429308f6be75898dd31c5f3c0bd4ed13d) |
| **Attack tx** | [`0x824b83f94bdc2e69b81f1cb2dfdf9d4aeed066114e3de29e3af59bd2d9355fc2`](https://bscscan.com/tx/0x824b83f94bdc2e69b81f1cb2dfdf9d4aeed066114e3de29e3af59bd2d9355fc2) |
| **Chain / block / date** | BNB Chain (chain id 56) / fork block **128,315,187**, one block before the attack / 18 October 2026 |
| **Compiler** | V9 `v0.8.20+commit.a1b79de6`, optimizer on, 185 runs ([_meta.json](sources/AiTradeHubContract_9B210D/_meta.json)). V6 and the whitelist `v0.8.19+commit.7dd6d404`, 200 runs |
| **Bug class** | V9 pays profits on credits in the older hubs that it has never seen before, and calculates them from the very beginning. A public Hardhat account on the whitelist opened the door for the attacker |

## TL;DR

In AlpsCon's AI Trade Hub, users deposit ALPS tokens as "credits". For these, they get a part of the profits in USDC. The project has published several versions of the contract.
The newest one, **V9**, also counts credits that are still in the older versions V8, V7 and V6.

V9 remembers for each user up to which point they have been paid. But if a **new** deposit appears in V6, V9 doesn't notice. At the next claim it sees the credits, finds no
stored starting point, and pays all profits **since the start of V9**.

1. The attacker borrows 1,027,990 USDC and buys 9.97 million ALPS.
2. They deposit them in V6. After the fee, 9,172,422 credits are there ([output.txt:505](output.txt)).
3. A few calls later, they claim in V9. The credits are only a moment old. V9 calculates 0.0361 USDC for each one, **331,311 USDC** in total. After fees, the attacker gets
   312,916 USDC ([output.txt:1095](output.txt)).
4. They withdraw the ALPS, sell them and repay the loan. **129,775.61 USDC** are left ([output.txt:360](output.txt)).

**How did they get in?** The hub is only for accounts on a whitelist. On this list was the first test account of Hardhat (`0xf39F…2266`). Its private key is
printed in the documentation of Hardhat, so anyone can use it.

In the real transaction, the attacker got 152,295.36 USDC. The difference of 22,519.75 USDC came from V7 and V8, and the PoC doesn't repeat this part.

---

## Background — what the hubs do

**Profit per share.** Paying thousands of users one by one would be too expensive. So the contract keeps one number, `profitPerShare`: the total profit of one credit since the start.
Each user has a starting point, `entryProfitPerShare`. The user gets:

> credits × (`profitPerShare` − `entryProfitPerShare`)

This only works if the starting point is set **at the moment when the credits come in**.

**The chain of versions.** Until a user has moved to V9 (`migrated`), V9 asks V8 for the user's credits. V8 asks V7, and V7 asks V6. The oldest one, V6, still accepted new deposits.

| | V6 | V9 |
|---|---|---|
| Address | `0x74F0…2405` | `0x9B21…0124` |
| New credits of the attacker | **9,172,422** | 0 |
| Profit per credit since the start | | **0.0361 USDC** |
| USDC in the contract | | 357,244 |

---

## The vulnerable code

### 1. V9 adds credits from the older versions

```solidity
function _getUserLockedAmount(address user) internal view returns (uint256) {
    Contributor memory contributor = contributors[user];
    uint256 user_locked_amount;
    if (!contributor.migrated)
        (,,,, user_locked_amount,,,,,) = getV8Stats(user);          // V8 → V7 → V6, value of this moment
    return contributor.lockedAmount + user_locked_amount;
}
```
([AITradeHubContract.sol:774-790](sources/AiTradeHubContract_9B210D/contracts_AITradeHub_AITradeHubContract.sol#L774-L790), shortened)

### 2. The starting point doesn't fit these credits

```solidity
function _calculateUserEarningByShares(address wallet) internal view returns (int256) {
    Contributor storage user = contributors[wallet];
    uint256 userLockedAmount = _getUserLockedAmount(wallet);        // ⚠️ includes credits that V9 has never seen
    int256 gross = (int256(userLockedAmount) * stats.profitPerShare) / int256(INTEREST_DECIMAL_PRECISION);
    int256 claimed = (int256(userLockedAmount) * user.entryProfitPerShare) / int256(INTEREST_DECIMAL_PRECISION);   // ⚠️ 0
    return gross - claimed;
}
```
([AITradeHubContract.sol:605-611](sources/AiTradeHubContract_9B210D/contracts_AITradeHub_AITradeHubContract.sol#L605-L611))

For credits in V9 itself, the contract is careful: before it adds credits, it calls `_updateUserProfitCheckpoint` and moves the starting point. A deposit in V6 can't do this, because V6 doesn't know V9.

### 3. The whitelist

```solidity
function _isVerified(address wallet) internal view override returns (bool) {
    return config.swapContract.isInWhiteList(wallet);
}
```

For the Hardhat account, the answer is `true` ([output.txt:1361-1362](output.txt)). For any other new address, it is `false` ([output.txt:1365-1366](output.txt)).

---

## Root cause — why it was possible

**V9 pays for time in which the credits didn't exist.** It takes the number of credits from now, but the starting point from the past.

| | Correct | What V9 did |
|---|---:|---:|
| Credits | 9,172,422 | 9,172,422 |
| Profit per credit now | 0.0361 USDC | 0.0361 USDC |
| Starting point | 0.0361 (now) | **0** (never set) |
| Payment | **0 USDC** | **331,311 USDC** |

This is 93% of all the USDC in V9.

**And the whitelist?** The public key is a serious mistake, and without it this attacker couldn't have called the hub. But it isn't the reason for the wrong payment. *Each* account on the
whitelist could do the same: deposit in V6 and claim in V9. If you only remove the Hardhat account, the other users can still take the money. If you correct the calculation,
the Hardhat account gets nothing, although it is still on the list. The test of the patch shows exactly this.

---

## Preconditions

- An account on the whitelist. Here: the public Hardhat account. With EIP-7702, the attacker gave it the code of their exploit contract.
- V6 still accepts deposits.
- The account has not moved to V9, and V9 has no starting point for it.
- V9 has distributed profits before and still has USDC.
- Money for a large deposit. Aave lent 1,027,990 USDC for a fee of 514 USDC.

---

## Attack walkthrough (with numbers from the trace)

| # | Step | Trace | Amount |
|---|---|---|---:|
| 1 | Loan from Aave | [:399](output.txt) | 1,027,990 USDC |
| 2 | Buy ALPS | [:467](output.txt) | 9,970,024 ALPS |
| 3 | Deposit in V6, fee 8% | [:494-505](output.txt) | 9,172,422 credits |
| 4 | `V6.migrate()`: the credits become active | [:519-526](output.txt) | |
| 5 | `V9.claimServiceResults()` | [:534](output.txt) | |
| | V9 asks V8, V7 and V6 for the credits | [:539-543](output.txt) | 9,172,422 credits |
| | V9 pays the user | [:1095](output.txt) | **312,915.56 USDC** |
| | Fees that also leave V9 | [:905](output.txt), [:1103](output.txt) | 1,926.21 + 16,469.24 USDC |
| 6 | Withdraw from V6, fee 5% | [:1192-1206](output.txt) | 8,713,801 ALPS |
| 7 | Sell ALPS | [:1268](output.txt) | 845,364.05 USDC |
| 8 | Repay the loan | [:1305](output.txt) | 1,028,504.00 USDC |
| 9 | Profit | [:1328](output.txt) | **129,775.61 USDC** |

The way through the hub was expensive: purchase, two fees and sale cost 182,626 USDC. The wrong payment was much larger.

---

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker<br/>(as the Hardhat account)
    participant V6 as Hub V6
    participant V9 as Hub V9

    A->>V6: deposit ALPS
    A->>V6: migrate()
    Note over V6: 9,172,422 credits,<br/>a moment old
    A->>V9: claimServiceResults()
    V9->>V6: how many credits? (over V8 and V7)
    V6-->>V9: 9,172,422
    Note over V9: Starting point = 0<br/>→ all profits since the start
    V9-->>A: 312,916 USDC
    A->>V6: withdraw
```

```mermaid
flowchart TD
    N["V9 sees credits in an older hub"] --> Q{"Were they there at the<br/>last checkpoint?"}
    Q -- "original code: not checked" --> F["Pay from the very beginning"]
    F --> X(["331,311 USDC for new credits"])
    Q -- "patched code: no" --> Z["Pay nothing for the past,<br/>remember them from now on"]
    Z --> Y(["0 USDC. They earn from the<br/>next distribution on"])
    style F fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style X fill:#ffcdd2,stroke:#c62828
    style Z fill:#c8e6c9,stroke:#2e7d32
    style Y fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Pay for older credits only from the moment when V9 has seen them.** This is the fix below. V7 and V8 have the same formula and need the same change.
2. **Take public test accounts off the whitelist.** `isInWhiteList(0xf39F…2266)` must be `false`. The owner can do this with
   [`removeAddressInWhiteList`](sources/SwapContract_9be357/contracts_SwapContract.sol#L148). The same is true for all other addresses with a known key.
3. **Close old versions for deposits** when a new version is active. Then no new credits can appear behind its back.
4. **Move users once, completely.** If credits are only counted after `migrate()` and get their starting point there, V9 doesn't need to ask older contracts.
5. **Test the connection between the versions:** deposit in the oldest one, claim in the newest one. The result must be 0.

---

## Fix

**Pay the profit index only on prior-hub credits the last checkpoint saw.** V9 now remembers, per
user, how many prior-hub (V8 → V7 → V6 chain) locked credits its last profit checkpoint covered, in
one new mapping appended after the last state variable. `_calculateUserEarningByShares` applies
`profitPerShare` to the user's own V9 credits plus the smaller of the prior-hub balance it can see
and that recorded amount; `_updateUserProfitCheckpoint` writes the record at both of its exits, and
the owner's `_performAutomation` also checkpoints a user whose earnings by shares are zero. No other
storage moves, the external interface is unchanged, and no constructor or immutable changes.

```diff
     mapping(address => mapping(address => mapping(address => uint256))) private allowances;
+    // FIX: prior-hub (V8 chain) locked credits covered by the user's last profit checkpoint
+    mapping(address => uint256) private checkpointedForeignLockedAmount;
     uint public constant CONTRACT_VERSION = 9;
 ...
                 contributor.lastFeeCharged = block.timestamp;
             }
-
+            else _updateUserProfitCheckpoint(user); // FIX: automation also starts covering prior-hub credits
         }
 ...
     function _calculateUserEarningByShares(address wallet) internal view returns (int256) {
         Contributor storage user = contributors[wallet];
-        uint256 userLockedAmount = _getUserLockedAmount(wallet);
+        uint256 userLockedAmount = _getUserEarningBase(wallet); // FIX: unseen prior-hub credits earn nothing
         int256 gross = (int256(userLockedAmount) * stats.profitPerShare) / int256(INTEREST_DECIMAL_PRECISION);
         int256 claimed = (int256(userLockedAmount) * user.entryProfitPerShare) / int256(INTEREST_DECIMAL_PRECISION);
         return gross - claimed;
 ...
         if (currentEarningByShares == 0) {
             contributor.entryProfitPerShare = stats.profitPerShare;
+            _checkpointForeignLockedAmount(user); // FIX
             return;
         }
 ...
         contributor.earningAmount += currentEarningByShares;
         contributor.entryProfitPerShare = stats.profitPerShare;
+        _checkpointForeignLockedAmount(user); // FIX
     }
 ...
+    // FIX: prior-hub credits earn this hub's index only up to the amount the last checkpoint saw
+    function _getUserEarningBase(address user) internal view returns (uint256){
+        uint256 ownLocked = contributors[user].lockedAmount;
+        uint256 foreignLocked = _getUserLockedAmount(user) - ownLocked;
+        return ownLocked + Math.min(foreignLocked, checkpointedForeignLockedAmount[user]);
+    }
+
+    // FIX: record the prior-hub credits a checkpoint covers (zero once migrated)
+    function _checkpointForeignLockedAmount(address user) internal {
+        checkpointedForeignLockedAmount[user] = _getUserLockedAmount(user) - contributors[user].lockedAmount;
+    }
```

**Why it stops the exploit.** The attack locks 9,172,422 ALPS of fresh credits on V6, then claims
on V9, which had never checkpointed the Hardhat account. On the original code V9 valued those
credits at its whole `profitPerShare` (0.0361 USDC per credit against an entry index of 0), which is
the 331,311 USDC that leaves V9 in the control test. With the fix the claim's checkpoint computes an
earnings base of `0 + min(9,172,422, 0) = 0`, so nothing is credited; it records the 9,172,422
credits and the current index, from which point they earn only future distributions. `claimAmount`
is capped at the uncredited `earningAmount`, the call reverts with `AITradeHubNoProfitToClaimError()`,
and the revert unwinds the V6 deposit and the flash loan: the attacker gains 0 USDC and V9 keeps its
357,244 USDC. Credits bought on V9 itself, and prior-hub credits after a checkpoint, earn exactly as
before.

**Provenance.** Derived. No post-mortem, fix commit or patched redeploy was found; the only public
analyses are the two X posts listed under References. The patch implements remediation item 1
above in V9. It deliberately leaves out two things: the whitelist entry for the public Hardhat
account (item 2) is an owner call (`removeAddressInWhiteList`), not a code change, and the V7 and
V8 hubs carry the same `_calculateUserEarningByShares` formula. Those two hubs are where the
22,519.75 USDC cascade of the real transaction came from; the PoC does not exercise them, and the
functionality test shows V9 still reporting their inflated earnings view (2,315.95 USDC for a fresh
92,000-credit V6 deposit) through `getV8Stats`. A V9 claim never pays that part (it is capped at
V9's own credited `earningAmount`), but V7 and V8 need the same change. Unmigrated users' prior-hub credits earn V9 distributions from their
first V9 checkpoint on, so a deployment would run the owner's `performAutomationByUser` over them
before the next distribution.

**Verified with Foundry.** The patched source
([patch/src/contracts/AITradeHub/AITradeHubContract.sol](patch/src/contracts/AITradeHub/AITradeHubContract.sol))
is compiled with the on-chain contract's exact compiler settings (the original source reproduces the
deployed bytecode), immutables carried over, and etched over V9 at the fork block
([patch/runtime/](patch/runtime/0x9b210da482217afc24074e57f6f8337fe07f0124.hex)).
[test/AlpsCon_patch.sol](test/AlpsCon_patch.sol) runs the PoC's own `AlpsConExploit` against both
versions. Its `setUp` switches forge to Prague with the `setEvmVersion` cheatcode for the EIP-7702
delegation; the original `testExploit()` needs `--evm-version prague` on the command line, because
this folder's `foundry.toml` says `cancun`.

```bash
_shared/run_poc.sh 2026-10-AlpsCon_exp --match-path test/AlpsCon_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_overClaimsHistoricalIndex` (control, original code) | PASS: attacker gains 129,775.607409916739393535 USDC; V9 loses 331,311.005 USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `AITradeHubNoProfitToClaimError()`; attacker gains 0, V9 keeps 357,244.04 USDC |
| `test_patched_newCreditsEarnFutureDistributions` (V9 deposits still earn) | PASS: 92,000 credits locked by the owner's automation earn 920 USDC from a +0.01 USDC/credit distribution; the claim pays 855.646 USDC after the withdrawal and monthly fees |
| `test_patched_checkpointedPriorHubCreditsEarn` (prior-hub credits still earn) | PASS: a fresh 92,000-credit V6 deposit gets none of V9's past index (original code: 3,323.07 USDC of it); after the owner's checkpoint the next +0.01 USDC/credit distribution adds exactly 920 USDC |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed V9. "Go to the fix" stops in `_getUserEarningBase`, where the fresh V6
credits are left out of the earnings base and the claim finds nothing to pay.

## How to reproduce
**This folder has an `anvil_state.json`**, so the offline harness replays the attack with no network. It loads the state onto a free local anvil port and rewrites the test's `http://127.0.0.1:8546` fork URL to that port:

```bash
_shared/run_poc.sh 2026-10-AlpsCon_exp -vvvvv
# loads anvil_state.json, runs forge against the local replay
# Suite result: ok. 2 passed; 0 failed; 0 skipped
```

`setUp` forks the replayed state at block **128,315,187**. `evm_version` is `cancun` (EIP-7702). The committed [output.txt](output.txt) is exactly this run — both tests pass.

An online run against a live BSC archive node works the same way; point the test's fork URL (or `BSC_RPC_URL`) at the archive:

```bash
BSC_RPC_URL=<bsc-archive> forge test --match-path test/AlpsCon_exp.sol -vvvvv
```

[output.txt](output.txt) is the full run of **both** tests. `testExploit()` executes the flash-loan leg, logs `Attacker USDC gain: 129775607409916739393535` [output.txt:360](output.txt), and asserts it within 1 USDC of **129,775.607409916739393535e18**. Expected tail:

```
[PASS] testExploit() (gas: 3089563)
...
[PASS] testWhitelistStillTrustsHardhatAccount() (gas: 14684)
Suite result: ok. 2 passed; 0 failed; 0 skipped
```

The on-chain net remains **152,295.3625 USDC**; the reconstruction replays 129,775.6074 of it.

*Reference: [decompiled exploit contract](https://decompiler.exvul.com/bsc/0xbe5d79b429308f6be75898dd31c5f3c0bd4ed13d) (URL in [test/AlpsCon_exp.sol](test/AlpsCon_exp.sol)). Attack tx [`0x824b83f9…5fc2`](https://bscscan.com/tx/0x824b83f94bdc2e69b81f1cb2dfdf9d4aeed066114e3de29e3af59bd2d9355fc2).*


## References

- https://x.com/DefimonAlerts/status/2112102178026308045 (@DefimonAlerts secondary analysis)

- https://x.com/exvulsec/status/2112118384464892127 (@exvulsec secondary analysis)
