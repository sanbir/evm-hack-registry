# Hyperhyper — worthless options lock collateral with no unlock

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57735-c-01-permanent-lock-due-to-missing-unlock-mechanism-for-opti.md -->
<!-- date: 2025-03 -->

## Key info

| | |
|---|---|
| **Protocol** | Hyperhyper |
| **Finding** | Pashov Audit Group C-01, AuditVault 57735 |
| **Vulnerable code** | `PositionInteractionFacet._lockLiquidity` and `StrategyView.isPayoffAvailable` |
| **Harm** | 1000 underlying tokens locked in the pool. The only exit releases 0. |
| **Chain** | local synthetic |

## TL;DR

Opening a call locks `sizeUa` of the underlying. The only function that can release that balance is `exerciseOrLiquidate`, and it runs only when `isPayoffAvailable` is true: the option is profitable (`payoff > 0`) and the timestamp is inside `[maturity, maturity + exerciseWindow]`. A worthless option is inside the window here and still fails the check, so exercise returns 0. The pool has no other withdraw. 1000 tokens stay in the pool and the depositor's balance is 0. The control adds `unlockWorthless`, which returns the same 1000.

## The vulnerable code

```solidity
function _lockLiquidity(uint8 opType, uint256 size) internal {
    if (opType == CALL) {
        // @> VULN: locked underlying has no unlock when payoff is 0 or the window is missed.
        lockedToken = lockedToken + size;
    } else if (opType == PUT) {
        lockedUsd = lockedUsd + size;
    }
}

function isPayoffAvailable(uint256 payoff) public view returns (bool) {
    bool inWindow = block.timestamp >= maturity && block.timestamp <= maturity + exerciseWindow;
    bool profitable = payoff > 0;
    return inWindow && profitable;
}

function exerciseOrLiquidate(uint256 payoff) external returns (uint256 released) {
    if (!isPayoffAvailable(payoff)) {
        return 0;
    }
    // release path — not reached when payoff is 0
}
```

The report's `isPayoffAvailable` also requires the caller to be the position owner. That check is true in this reduction. The failing conjunct is `payoff > 0`. The same function fails when the timestamp is past `maturity + exerciseWindow`; that second case needs a later block, so this run uses the worthless-option case, which is in the report and fits one block.

## Root cause

Lock and unlock are not paired. `_lockLiquidity` runs on open. The matching decrease of `lockedToken` exists only on the exercise path, and exercise is gated on a positive payoff inside a finite window. An option that expires worthless, or that nobody exercises in time, never takes that path. Nothing else moves the tokens.

## Preconditions

A call is opened with `sizeUa = 1000` underlying. Payoff is 0. `block.timestamp` is `maturity` (1), and the window is 7 days, so the position is inside the window. No role is required to observe the failed withdraw.

## Attack walkthrough

1. The depositor approves the pool and `openCall(1000 ether)` pulls the tokens in.
2. The call branch sets `lockedToken` to 1000.
3. `isPayoffAvailable(0)` is false: the window check passes, `payoff > 0` does not.
4. `exerciseOrLiquidate(0)` returns 0 and does not transfer.
5. The pool still holds 1000. The depositor holds 0. `released` is 0.

The vulnerable pool has no other withdraw, so the 1000 cannot move. The control is a pool with the same failed exercise plus `unlockWorthless`. After that call the depositor holds 1000 again and the pool holds 0.

## Diagrams

```mermaid
flowchart TD
    A["Depositor posts 1000 underlying"] --> B["VULN: lockedToken increases by 1000"]
    B --> C["Payoff is 0 inside the exercise window"]
    C --> D["isPayoffAvailable returns false"]
    D --> E["exerciseOrLiquidate releases 0"]
    E --> F["1000 tokens stuck, no other withdraw"]
```

## Impact

The liquidity provider cannot withdraw 1000 underlying. The tokens are not paid to a counterparty; they sit in the pool with `lockedToken == 1000` and no successful release. The report also describes an attacker opening many cheap options and never exercising, which locks the same way. This run is one worthless call for a measured 1000.

## Remediation

Add an unlock for options whose payoff is 0 or whose exercise window has passed, and call it from a permissionless settle path. Do not leave `lockedToken` decreasable only from `exerciseOrLiquidate`.

## Fix

**Settle worthless or expired options and unlock their collateral.** `exerciseOrLiquidate` no
longer returns 0 when `isPayoffAvailable` is false: from maturity on, a worthless or expired option
is settled. The pool records each writer's call collateral in `lockedTokenOf` (a mapping appended
after the last state variable), and the new `_unlockLiquidity` is the counterpart of
`_lockLiquidity`. A profitable exercise inside the window releases only that writer's
`lockedTokenOf` through `_unlockLiquidity`, so one writer cannot take another's collateral.
No existing variable is moved and no function signature changes.

```diff
     uint256 public lockedUsd;
+    mapping(address => uint256) public lockedTokenOf; // FIX: call collateral locked per writer (appended)
 
     function openCall(uint256 sizeUa) external {
         token.transferFrom(msg.sender, address(this), sizeUa);
+        lockedTokenOf[msg.sender] = lockedTokenOf[msg.sender] + sizeUa; // FIX: record whose collateral it is
         _lockLiquidity(CALL, sizeUa);
     }
 
     function _lockLiquidity(uint8 opType, uint256 size) internal {
         if (opType == CALL) {
-            // @> VULN: locked underlying has no unlock when payoff is 0 or the window is missed.
+            // FIX: this lock is now paired with _unlockLiquidity (exercise or settle).
             lockedToken = lockedToken + size;
 
     function exerciseOrLiquidate(uint256 payoff) external returns (uint256 released) {
         if (!isPayoffAvailable(payoff)) {
-            return 0;
+            // FIX: an option that is worthless at maturity, or past its window, is settled:
+            // its collateral is unlocked and returned to the writer instead of staying locked.
+            if (block.timestamp < maturity) return 0;
+            uint256 back = lockedTokenOf[msg.sender];
+            lockedTokenOf[msg.sender] = 0;
+            _unlockLiquidity(CALL, back);
+            token.transfer(msg.sender, back);
+            return back;
         }
-        uint256 out = lockedToken;
-        lockedToken = 0;
+        // FIX: exercise releases only this writer's collateral, the same way settle does.
+        uint256 out = lockedTokenOf[msg.sender];
+        lockedTokenOf[msg.sender] = 0;
+        _unlockLiquidity(CALL, out);
         token.transfer(msg.sender, out);
         return out;
     }
+
+    /// FIX: the unlock that _lockLiquidity was missing.
+    function _unlockLiquidity(uint8 opType, uint256 size) internal {
+        if (opType == CALL) {
+            lockedToken = lockedToken - size;
+        } else if (opType == PUT) {
+            lockedUsd = lockedUsd - size;
+        }
+    }
```

**Why it stops the exploit.** The harm is the failed exit: a worthless call inside the window gets
0 back from `exerciseOrLiquidate(0)` and its 1000 underlying stay locked. With the fix the same call
settles the option at maturity, `lockedToken` drops from 1000 to 0 and the 1000 go back to the
depositor. The run's check that nothing was released (`if (released != 0) revert("withdraw succeeded")`)
reverts with `withdraw succeeded` and the whole run is rolled back. Replaying the same steps without that check,
`exerciseOrLiquidate(0)` returns 1000, the pool holds 0 and the depositor holds 1000.

**Provenance.** Pashov Audit Group's recommendation for C-01: implement an unlock mechanism for
options that expire worthless or are not exercised in the window. The report names a fixes-review
commit in the Hyperhyperfi/protocol repository, but that repository is not public and the report
gives no fix detail for this finding, so the code is ours. It follows the write-up's Remediation:
the unlock sits on the existing permissionless exit rather than a new owner-only function. In this
reduction the collateral belongs to the depositor who opened the call, so settle and a profitable
exercise both return that writer's `lockedTokenOf`, not the global lock. In the real protocol the
unlock only decreases `lockedToken`, which frees the pool's liquidity for LP withdrawals.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57735-c-01-permanent-lock-due-to-missing-unlock-mechanism-for-opti.sol](patch/src/test/57735-c-01-permanent-lock-due-to-missing-unlock-mechanism-for-opti.sol);
[test/57735-c-01-permanent-lock-due-to-missing-unlock-mechanism-for-opti_patch.sol](test/57735-c-01-permanent-lock-due-to-missing-unlock-mechanism-for-opti_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_locks_tokens_with_no_withdraw` (control, original code) | PASS: 1000 locked, exercise releases 0, pool holds 1000, depositor 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `withdraw succeeded`; the same steps release 1000, `lockedToken` 0, pool 0, depositor 1000 |
| `test_patched_settleReturnsOnlyOwnCollateral` (functionality) | PASS: two writers (1000 and 500); each settle returns only the caller's own collateral, a second settle returns 0 |
| `test_patched_expiredOptionIsSettled` (functionality) | PASS: a profitable option past its window settles and returns its 1000 |
| `test_patched_exerciseAndPreMaturityUnchanged` (functionality) | PASS: nothing is released before maturity; one writer's profitable exercise in the window still releases their 1000 |
| `test_patched_exercisePaysOnlyOwnCollateral` (functionality) | PASS: Alice exercises 1000 of 1500 locked; Bob's 500 stays locked and his later settle pays 500 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed pool. "Go to the fix" stops in `exerciseOrLiquidate`, where the
worthless option is settled instead of returning 0.

## How to reproduce

```bash
cd 57735-c-01-permanent-lock-due-to-missing-unlock-mechanism-for-opti_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/57735-c-01-permanent-lock-due-to-missing-unlock-mechanism-for-opti.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Hyperhyper-security-review_2025-03-30.md
