# LoopFi PrelaunchPoints — H-01: availability-of-deposit invariant can be bypassed

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/33354-h-01-availability-of-deposit-invariant-can-be-bypassed-code4.md -->

**Protocol:** LoopFi (Loop Protocol prelaunch staking)
**Source:** Code4rena *2024-05-loop* — [report](https://code4rena.com/reports/2024-05-loop) · finding [#33354](https://github.com/code-423n4/2024-05-loop-findings/issues/33)
**Real code:** [`code-423n4/2024-05-loop` `src/PrelaunchPoints.sol`](https://github.com/code-423n4/2024-05-loop/blob/main/src/PrelaunchPoints.sol) (commit `20d9013`), Solidity 0.8.20, OpenZeppelin 5.0.2.

This POC deploys the **real, unmodified** `PrelaunchPoints.sol` (byte-identical to the audited source — see `src/loop/PrelaunchPoints.sol`) together with the project's own real mocks (`MockLpETH`, `MockLpETHVault`, `LRToken`). The only stand-in is the truly-external, out-of-scope 0x `ExchangeProxy`, modelled by a minimal contract that honours the exact interface `PrelaunchPoints` uses (pull the approved sell-token, return the swapped ETH). No mainnet fork — everything is deployed fresh in an empty genesis.

## Root cause

The audited claim path for wrapped-LRT tokens converts the swapped ETH into `lpETH` **1:1**, but reads the amount to mint from the contract's *entire* ETH balance:

```solidity
// PrelaunchPoints._claim  (src/PrelaunchPoints.sol:259-263)
_fillQuote(IERC20(_token), userClaim, _data);      // swaps LRT -> ETH into this contract

// Convert swapped ETH to lpETH (1 to 1 conversion)
claimedAmount = address(this).balance;             // @> whole balance, NOT just the swap output
lpETH.deposit{value: claimedAmount}(_receiver);
```

`claimedAmount` is meant to be only the ETH bought from the caller's own swap (`buyAmount`). Because it is `address(this).balance`, **any other ETH sitting in the contract is minted as `lpETH` to the claimer.** The contract's own `receive()` even documents that directly-sent ETH is "locked forever" — but the LRT claim path lets an attacker sweep it.

This breaks two of the audit's stated main invariants:
- *"Deposits are active up to the lpETH/lpETHVault contracts are set"* — fresh ETH injected **after** activation becomes `lpETH`, bypassing the `onlyBeforeDate(loopActivation)` lock gate.
- *"Users that deposit ETH/WETH get the correct amount of lpETH on claim (1 to 1 conversion)"* — the claimer mints far more than their locked position is worth.

The fix (confirmed by the team) is to set `claimedAmount` to the swap's `buyAmount`, not the balance.

## Exploit walkthrough (concrete numbers)

Attacker holds a **1 LRT** locked position (worth 1 ETH at swap). Deposits are then closed and `convertAllETH` sweeps the contract (balance → 0). **10 ETH** of unrelated / "locked-forever" ETH later lands in the contract.

1. Attacker `claim(LRT, 100%, TransformERC20, data)`.
2. `_validateData` accepts the real 0x `TransformERC20` calldata; `_fillQuote` swaps 1 LRT → **1 ETH** into the contract (balance now `10 + 1 = 11 ETH`).
3. `claimedAmount = address(this).balance = 11 ETH` → `lpETH.deposit` mints **11 lpETH** to the attacker.

| Quantity | Value |
|---|---|
| Attacker locked position | 1 LRT (= 1 ETH fair swap) |
| Stray / locked-forever ETH in contract | 10 ETH |
| `lpETH` minted to attacker | **11 lpETH** |
| Fair 1:1 entitlement | 1 lpETH |
| **Stolen (excess)** | **10 ETH** worth of `lpETH` |

The attacker walks away with 11 `lpETH` (redeemable 1:1) for a 1-LRT position — a net **+10 ETH** at the expense of the stray ETH holder.

```mermaid
sequenceDiagram
    actor A as Attacker
    participant P as PrelaunchPoints (real)
    participant X as 0x ExchangeProxy
    participant L as lpETH

    Note over P: deposits closed, convertAllETH done, balance = 0
    A->>P: lock(LRT, 1) earlier (locked position)
    Note over P: 10 ETH stray/"locked forever" ETH arrives<br/>balance = 10 ETH
    A->>P: claim(LRT, 100%, TransformERC20, data)
    P->>X: _fillQuote: swap 1 LRT
    X-->>P: send 1 ETH (balance = 11 ETH)
    Note over P: claimedAmount = address(this).balance = 11 ETH
    P->>L: deposit{value: 11 ETH}(attacker)
    L-->>A: mint 11 lpETH
    Note over A: fair = 1 lpETH#59; stole 10 ETH
```

## Fix

**Mint lpETH only for the ETH the claimer's own swap bought.** `_claim()` records the
contract's ETH balance before the LRT swap and sets `claimedAmount` to the increase, instead of
to `address(this).balance`. Two lines of `_claim()` change; storage layout and external interface
stay the same. This is the balance-delta fix LoopFi shipped after the audit
([loop-prelaunch-contracts commit e1cd020](https://github.com/LoopFi/loop-prelaunch-contracts/commit/e1cd020b53f47475d0849bbd57fc9ffd47e307a2)),
applied to this ETH-based version of the contract.

```diff
             _validateData(_token, userClaim, _exchange, _data);
             balances[msg.sender][_token] = userStake - userClaim;
 
-            // At this point there should not be any ETH in the contract
+            uint256 balanceEthBefore = address(this).balance; // FIX: snapshot ETH already held
             // Swap token to ETH
             _fillQuote(IERC20(_token), userClaim, _data);
 
             // Convert swapped ETH to lpETH (1 to 1 conversion)
-            claimedAmount = address(this).balance; // @> VULN: whole balance, not just swap output
+            claimedAmount = address(this).balance - balanceEthBefore; // FIX: only the ETH this swap bought
             lpETH.deposit{value: claimedAmount}(_receiver);
```

**Why it stops the exploit.** The attack relies on `_claim()` minting lpETH for every wei in the
contract. With the fix, the 10 ETH sent in before the claim is part of the snapshot, so the
1-LRT swap that brings the balance to 11 ETH mints `11 - 10 = 1` lpETH, the fair 1:1 amount. The
10 ETH is minted to no one and stays in the contract. In the PoC the exploit's own check
`require(mintedLpETH == 11 ether, "no over-mint")` then fails and the whole run reverts.

**Provenance.** The auditor recommended setting `claimedAmount` to the ETH bought by the swap,
and LoopFi confirmed the issue. In the post-audit code LoopFi first made `receive()` revert
outside swaps ([commit 614cfd4](https://github.com/LoopFi/loop-prelaunch-contracts/commit/614cfd4b903a99887e88efeea7040483e0ec4698)),
then moved the contract from ETH to WETH and, in commit e1cd020 ("avoid weth laundering"),
snapshotted the WETH balance before `_fillQuote` and minted only the difference. The patch takes
only that balance-delta change, with `address(this).balance` in place of `WETH.balanceOf`; the
WETH migration, the `receive()` gate and the other audit fixes in those commits are left out. The
balance delta also covers ETH that cannot be refused, such as ETH forced in by `selfdestruct`.
The finding's second scenario (a donation just before `convertAllETH` raising every ETH locker's
share) is out of scope for this patch: `convertAllETH` is unchanged, and the auditor suggested
no fix was likely needed there.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/33354-h-01-availability-of-deposit-invariant-can-be-bypassed-code4.sol](patch/src/test/33354-h-01-availability-of-deposit-invariant-can-be-bypassed-code4.sol);
[test/33354-h-01-availability-of-deposit-invariant-can-be-bypassed-code4_patch.sol](test/33354-h-01-availability-of-deposit-invariant-can-be-bypassed-code4_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_H01_disallowedDepositAndTheftViaBalanceClaim` (control, original code) | PASS: 11 lpETH minted for a 1-LRT position, 10 ETH stolen, contract balance 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `no over-mint`; no lpETH minted, the 1-LRT position is untouched |
| `test_patched_strayEthNotSwept` (same steps without the exploit's check) | PASS: the claim mints 1 lpETH; the 10 stray ETH stays in `PrelaunchPoints` |
| `test_patched_claimsStillWork` (honest users) | PASS: an ETH locker claims 5 lpETH; an LRT locker claims 50% (2 lpETH), then stakes the rest (2 stlpETH); no ETH left behind |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `_claim()`. "Go to the fix" stops on the line that now mints only
the 1 ETH the swap bought.

## Reproduce

```bash
_shared/run-poc/run_poc.sh 33354-h-01-availability-of-deposit-invariant-can-be-bypassed-code4_exp -vvvvv
```

Asserts `lpETH` minted to attacker `== 11 ether`, fair `== 1 ether`, stolen excess `== 10 ether`, and the contract's stray ETH is swept to `0`.

Sources: [AuditVault #33354](https://github.com/Auditware/AuditVault/blob/main/findings/33354-h-01-availability-of-deposit-invariant-can-be-bypassed-code4.md), [Code4rena 2024-05-loop report](https://code4rena.com/reports/2024-05-loop).
