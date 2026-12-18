# AlpsCon AI Trade Hub — a public Hardhat address is whitelisted, and a zero entry index pays the historical USDC index

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/access-control/broken-logic · vuln/logic/missing-check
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
| **Bug class** | `onlyVerified` still accepts the published Hardhat account, and V9's share-earnings formula applies the full stored `profitPerShare` to a prior-hub balance whose `entryProfitPerShare` is still zero |

## TL;DR
AlpsCon's AI Trade Hub sells ALPS "service credits" and later pays USDC "service results" from a per-share index. Reward entrypoints are gated by `onlyVerified`, which is `SwapContract.isInWhiteList`. At the fork block that list still contains `0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266`, Hardhat's default account #0. Its private key is the one Hardhat publishes. The attacker does not steal a user key. They sign an EIP-7702 authorization for that address, point it at their own code, and every hub call from it passes the whitelist.

The second bug is the index. V9 `_getUserLockedAmount` adds the previous hub's locked balance while `contributors[user].migrated` is false, and `_calculateUserEarningByShares` multiplies that balance by `stats.profitPerShare` and subtracts `entryProfitPerShare`. A brand-new record has `entryProfitPerShare == 0`, so the account is paid the whole accumulated index, not the index growth since its own deposit.

The PoC flash-borrows **1,027,990 USDC** (18-decimal BSC USDC) from Aave V3, buys ALPS, deposits on the still-open V6 hub, calls `V6.migrate()` so the new credits become locked, then `V9.claimServiceResults()`. It withdraws the stake, sells the ALPS, and repays the loan. The test asserts a reconstructed net of **129,775.607409916739393535 USDC**, logged at [output.txt:360](output.txt). The header's on-chain net is **152,295.3625 USDC**. The committed [output.txt](output.txt) is the full offline run: `testExploit()` passes with the profit above, and `testWhitelistStillTrustsHardhatAccount()` proves the whitelist — `isInWhiteList` returns true for the Hardhat account [output.txt:1361](output.txt)–[output.txt:1362](output.txt) and false for `0x…dEaD` [output.txt:1365](output.txt)–[output.txt:1366](output.txt).

## Background — what the hubs do
Each hub version holds ALPS as service credits (`payableERC20`) and pays USDC (`paymentERC20`). `purchaseServiceCredits` pulls ALPS, takes `contributionFee / 1000`, and credits the rest as `pendingAmount`. A later conversion moves pending into `lockedAmount`. Distributions do not pay users directly. `_distributeServiceResults` adds `amount * 1e10 / totalLocked` to `stats.profitPerShare`. A user's unpaid result is locked credits times the index gap since `entryProfitPerShare`.

The versions are chained. V6 `migrate()` pulls V4/V5 credit and USDC balances into V6 and then converts pending credits to locked. V9 `migrate()` pulls the V8 record across. Until that flag is set, V9's views still read V8 via `getV8Stats`, and V8's own `getStats` is what surfaces the stake sitting on the earlier hub. `claimServiceResults` is the cash-out: it checkpoints the index, then transfers USDC minus `withdrawalFee`.

ALPS and USDC on this deployment are both 18-decimal BEP-20s. USDC is `0x8AC76a51cc950d9822D68b83fE1Ad97B32Cd580d`. ALPS is `0x5870357Dfa6A11d3Fe45D775C21eD9ae60Ac4BeF`. The project router is `0x7227D229BE754fA49F416d48e8EAa121184b1721`. Aave V3 pool is `0x6807dc923806fE8Fd134338EABCA509979a7e0cB`.

## The vulnerable code
Verified V9 source, not a reconstruction. `onlyVerified` is the only gate on deposit, migrate, and claim.

```solidity
modifier onlyVerified() {
    if (!_isVerified(msg.sender)) revert AITradeHubNotVerifyError();
    _;
}

function _isVerified(address wallet) internal view override returns (bool) {
    return config.swapContract.isInWhiteList(wallet);
}
```

`SwapContract.isInWhiteList` is a plain mapping read ([contracts_SwapContract.sol](sources/SwapContract_9be357/contracts_SwapContract.sol)). Nothing binds the entry to a signature, a deposit age, or "not a publicly known key". At block 128,315,187 the Hardhat account is in the mapping and a fresh address is not [output.txt:1361](output.txt)–[output.txt:1366](output.txt).

### The index pays a balance that never earned it
`_getUserLockedAmount` adds the previous hub's locked credits whenever this hub's own `migrated` flag is still false. `_calculateUserEarningByShares` then treats `entryProfitPerShare == 0` as "never paid":

```solidity
function _calculateUserEarningByShares(address wallet) internal view returns (int256) {
    Contributor storage user = contributors[wallet];
    uint256 userLockedAmount = _getUserLockedAmount(wallet);
    int256 gross = (int256(userLockedAmount) * stats.profitPerShare) / int256(INTEREST_DECIMAL_PRECISION);
    int256 claimed = (int256(userLockedAmount) * user.entryProfitPerShare) / int256(INTEREST_DECIMAL_PRECISION);
    return gross - claimed;
}

function _getUserLockedAmount(address user) internal view returns (uint256) {
    Contributor memory contributor = contributors[user];
    uint256 user_locked_amount;
    if (!contributor.migrated)
        (,,,, user_locked_amount,,,,,) = getV8Stats(user);
    return contributor.lockedAmount + user_locked_amount;
}
```

`INTEREST_DECIMAL_PRECISION` is `1e10`. `getV8Stats` is `config.aiTradeHubContractV8.getStats(wallet)`. `_claimServiceResults` checkpoints that product into `earningAmount` and sends `claimAmount` minus the withdrawal fee in `paymentERC20`. It never checks that `entryProfitPerShare` was stored at the moment the included balance was created.

V6 `purchaseServiceCredits` only requires `onlyVerified`. Its `migrate()` ends in `_convertPendingToLocked`, so a deposit made in the same call sequence becomes `lockedAmount` on V6 before V9's claim reads back through the version chain. V6 `migrate()` is also `onlyVerified` and otherwise unrestricted ([contracts_AITradeHubContract.sol](sources/AiTradeHubContract_74F091/contracts_AITradeHubContract.sol) `_migrate`).

## Root cause — why it was possible
1. **The whitelist credential is public.** `0xf39F…2266` is Hardhat account #0. Anyone can sign for it. EIP-7702 lets the attacker install their contract as that account's code and then call the hubs as the whitelisted address. A fresh address fails the same check [output.txt:1365](output.txt)–[output.txt:1366](output.txt).
2. **Unmigrated prior-hub balances are added to the earnings base.** V9 counts `getV8Stats(user).user_locked_amount` until `contributor.migrated` is set. A same-transaction deposit that lands in that view is indistinguishable from a balance that was locked when `profitPerShare` was accrued.
3. **`entryProfitPerShare` defaults to zero and is not set when the foreign balance is first observed.** Gross earnings are `locked * profitPerShare / 1e10`. The subtraction term is zero, so the claim is the full historical index, not the delta since deposit.
4. **Claim, deposit, and migrate are the same privilege.** Passing `onlyVerified` once is enough to buy credits, lock them, and cash the index. No keeper, age, or manager step sits between them.

## Preconditions
- The Hardhat account is still in `SwapContract`'s whitelist. True at block 128,315,187 [output.txt:1362](output.txt). False for an arbitrary address [output.txt:1366](output.txt).
- V6 still accepts `purchaseServiceCredits`. Later hubs are the ones that hold the accumulated `profitPerShare`.
- The caller can sign an EIP-7702 authorization for the Hardhat account. That key is the published Hardhat default, not a user secret. The raw key is in [test/AlpsCon_exp.sol](test/AlpsCon_exp.sol); it is not repeated here.
- Working capital is a flash loan. Aave V3 `flashLoanSimple` of **1,027,990 USDC**, repaid with premium inside the callback. No privilege on Aave, the router, or the hubs beyond the whitelist.
- The V7/V8 USDC that the real transaction also sent to the EOA is extra. The reconstruction does not depend on it.

## Attack walkthrough (with numbers from the trace)
The committed [output.txt](output.txt) is the full offline run. `forge` reports `Ran 2 tests` [output.txt:354](output.txt), `[PASS] testExploit()` at gas 3,089,563 [output.txt:355](output.txt) and `[PASS] testWhitelistStillTrustsHardhatAccount()` at gas 14,684 [output.txt:1347](output.txt). `setUp` forks the replayed state at block **128,315,187** [output.txt:364](output.txt), and `testExploit()` logs `Attacker USDC gain: 129775607409916739393535` [output.txt:360](output.txt). The steps below are the body of `testExploit()` in [test/AlpsCon_exp.sol](test/AlpsCon_exp.sol); amounts are that file's constants and header unless a trace line is cited.

| Step | What happens | Figure |
|---|---|---|
| 1 | Fork one block before the attack tx | block 128,315,187 [output.txt:364](output.txt) |
| 2 | `isInWhiteList(0xf39F…2266)` | `true` [output.txt:1361](output.txt)–[output.txt:1362](output.txt) |
| 3 | `isInWhiteList(0x…dEaD)` | `false` [output.txt:1365](output.txt)–[output.txt:1366](output.txt) |
| 4 | Sign EIP-7702 delegation of the Hardhat account to `AlpsConExploit`, `prank` the attacker EOA, call `run` | traced in `testExploit()` [output.txt:355](output.txt) |
| 5 | Aave V3 `flashLoanSimple` of USDC | **1,027,990 USDC**. Header repayment **1,028,503.995 USDC** (principal plus **513.995** premium) |
| 6 | Router `swap` USDC to ALPS, `V6.purchaseServiceCredits` | Header: about **9,970,024 ALPS** bought, **8%** fee, **9,172,422.1045410368 ALPS** left staked (`STAKED_ALPS`) |
| 7 | `V6.migrate()` then `V9.claimServiceResults()` | Header: about **312,915 USDC** paid to the delegated account on the reconstructed leg |
| 8 | `V6.withdrawFunds(STAKED_ALPS)`, sell ALPS back | Header: about **845,364 USDC** |
| 9 | Repay Aave, sweep surplus to the attacker EOA | Asserted net **129,775.607409916739393535 USDC**, logged [output.txt:360](output.txt) |

Header arithmetic for the reconstructed leg, rounded to the figures the test itself uses: claim plus ALPS sale, minus the **1,028,503.995 USDC** repayment, is the asserted net. The same header says the real transaction netted **152,295.3625 USDC**, of which **1,966.07 + 20,553.69 = 22,519.75 USDC** left the V7 and V8 hubs directly to the EOA inside the real `claimServiceResults`. Subtracting the asserted reconstruction from the on-chain net leaves **22,519.755090083260606465 USDC**, the same cascade. The test's `assertApproxEqAbs` tolerance is **1 USDC**. Steps 4–9 all run inside `testExploit()` and are traced in [output.txt](output.txt), ending in the gain log [output.txt:360](output.txt).

Suite tail of the saved file [output.txt:1371](output.txt): `ok. 2 passed; 0 failed; 0 skipped`, confirmed by [output.txt:1373](output.txt): `2 tests passed, 0 failed, 0 skipped`.

## Diagrams
```mermaid
sequenceDiagram
    participant A as Attacker EOA
    participant H as Hardhat account 0xf39F
    participant V6 as Hub V6
    participant V9 as Hub V9
    participant W as SwapContract whitelist
    A->>H: EIP-7702 delegation plus run
    H->>W: onlyVerified reads isInWhiteList
    W-->>H: true at block 128315187
    H->>V6: purchaseServiceCredits then migrate
    V6-->>V6: new ALPS becomes lockedAmount
    H->>V9: claimServiceResults
    V9-->>V9: locked times profitPerShare, entry index 0
    V9-->>H: historical USDC service results
```

## Remediation
1. **Delete the Hardhat address from the whitelist and stop treating that mapping as an allowlist of EOAs that can be delegated.** `isInWhiteList(0xf39F…2266)` must be false. Any other address whose key is published (default Anvil accounts, documentation keys) has the same hole. EIP-7702 means possession of the key is possession of the code that runs as that account.
2. **Do not include another hub's balance in `_getUserLockedAmount` until `entryProfitPerShare` is set to the current `profitPerShare`.** The checkpoint in `_addLockedAmount` already does this for locally added credits. The `getV8Stats` addend skips it. On first observation of a foreign balance, set the entry index, or ignore that balance in `_calculateUserEarningByShares` until `migrate()` copies it and checkpoints.
3. **`migrate()` should checkpoint before it adds locked credits, and it should not leave `migrated == false` on a later hub that is already reading this balance.** V9 pays while its own `migrated` flag is still false. Either claim must require a migrate that sets the entry index first, or the view must not sum unmigrated foreign credits into gross earnings.
4. **Pay only index growth accrued while the credits were locked on this contract.** Store `(amount, profitPerShare)` at credit creation. `gross - claimed` against a zero entry index is a full-history payout.
5. **Separate the USDC custody from the claim math.** The real transaction also moved V7 and V8 USDC to the EOA from inside the V9 claim. A claim should transfer only this contract's computed net, from this contract's balance, and never pull sibling-hub balances to `msg.sender`.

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
analyses are the two X posts listed under References. The patch implements remediation items 2 and
4 above in V9. It deliberately leaves out two things: the whitelist entry for the public Hardhat
account (item 1) is an owner call (`removeAddressInWhiteList`), not a code change, and the V7 and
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
