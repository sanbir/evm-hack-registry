# Connext fulfill — a failed helper keeps a 1000 approval and spends the next deposit

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/state-update · vuln/dependency/unsafe-external-call

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/25506-h-05-approval-is-not-reset-if-the-call-to-ifulfillhelper-fai.md -->
<!-- date: 2021-07 -->

## Key info

| | |
|---|---|
| **Protocol** | Connext TransactionManager |
| **Finding** | Code4rena 2021-07 H-05, AuditVault 25506 |
| **Vulnerable code** | `TransactionManager.fulfill` catch path |
| **Harm** | The helper pulls 1000 NEXT from the next deposit with the approval the catch left behind |
| **Chain** | local synthetic |

## TL;DR

`fulfill` approves `callTo` for `toSend`, then calls `addFunds`. The helper reverts. The catch transfers the 1000 to the user and does not set the allowance back to 0. A later 1000 deposit is pulled by that leftover approval. The control approves 0 in the catch, and the same pull reverts, leaving the later deposit in the bridge.

## The vulnerable code

```solidity
require(token.approve(callTo, toSend), "fulfill: APPROVAL_FAILED");
try IFulfillHelper(callTo).addFunds(user, transactionId, address(token), toSend) {}
catch {
    // @> VULN: the fallback transfer runs and the approval of callTo is left in place
    require(token.transfer(receivingAddress, toSend), "fulfill: TRANSFER_FAILED");
}
```

The control adds `token.approve(callTo, 0)` after the fallback transfer.

## Root cause

The approval is granted before the external call and is not inside the successful path only. A revert in the helper skips every line that would have consumed the allowance, and the catch does not clear it. The allowance stays equal to `toSend`.

## Preconditions

`toSend` is 1000e18 of an ERC-20. `callTo` is a contract whose `addFunds` reverts. The bridge later receives another 1000e18. Anyone who can call the helper can then `transferFrom` the bridge.

## Attack walkthrough

1. The bridge is funded with 1000e18 and `fulfill` approves the helper.
2. `addFunds` reverts. The catch pays the user 1000e18. The allowance is still 1000e18.
3. Another 1000e18 is minted to the bridge.
4. The helper `transferFrom`s that 1000e18 to the sink. The bridge is empty.

## Diagrams

```mermaid
flowchart TD
    A["Approve helper for 1000"] --> B["addFunds reverts"]
    B --> C["VULN: catch pays the user and leaves the approval"]
    C --> D["Another 1000 arrives at the bridge"]
    D --> E["Helper transferFrom pulls that 1000"]
```

## Impact

The helper takes 1000e18 that arrived after the failed fulfill. The user already received the original 1000e18, so the second 1000e18 is an extra loss from the bridge. The control's reset makes the pull revert and the second 1000e18 stays.

## Remediation

Approve the helper only inside the successful path, or set the allowance to 0 in the catch. Connext patched this in [nxtp pull 39](https://github.com/connext/nxtp/pull/39).

## Fix

**Clear the helper's allowance when addFunds reverts.** The catch still transfers `toSend` to the user, then calls `approve(callTo, 0)`. That is the only change. The approval before the call stays, a successful `addFunds` does not clear an allowance the helper left unspent, and the storage layout and the external interface are unchanged. This is the reset Connext shipped in [nxtp pull 39](https://github.com/connext/monorepo/pull/39).

```diff
        require(token.approve(callTo, toSend), "fulfill: APPROVAL_FAILED");
        try IFulfillHelper(callTo).addFunds(user, transactionId, address(token), toSend) {}
        catch {
-            // @> VULN: the fallback transfer runs and the approval of callTo is left in place
            require(token.transfer(receivingAddress, toSend), "fulfill: TRANSFER_FAILED");
+            require(token.approve(callTo, 0), "fulfill: APPROVAL_RESET_FAILED"); // FIX: reset on failure
        }
```

**Why it stops the exploit.** `run()` approves the helper for 1000 NEXT, `addFunds` reverts, and the catch pays the user. `approve(callTo, 0)` leaves `allowance(bridge, helper)` at 0, so `run()`'s check that the allowance is still 1000 reverts with `allowance left`. The mint, the payment and the later pull roll back: the sink holds 0 and the bridge is not drained. Replaying those steps after the revert, the user receives 1000 NEXT, the allowance is 0, and the helper's `transferFrom` of the next 1000 reverts. The bridge keeps that 1000.

**Provenance.** Code4rena H-05 recommended resetting the approval when `IFulfillHelper` fails, or placing it inside the try/catch. Connext shipped the reset in [nxtp pull 39](https://github.com/connext/monorepo/pull/39) (commit [c67e4a1](https://github.com/connext/monorepo/commit/c67e4a16da5ef3d92976e077eab7d99cd0809cd4)): `FulfillInterpreter.execute` increases the allowance, and on a failed external call transfers to the fallback and then `decreaseERC20Allowance(callTo, amount)`. This PoC sets the allowance with `approve(callTo, toSend)`. A reverting `addFunds` rolls back any spend, so the allowance is still exactly `toSend`, and `approve(callTo, 0)` is that decrease. `TransactionManagerFixed`, the control already in the file, is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/25506-h-05-approval-is-not-reset-if-the-call-to-ifulfillhelper-fai.sol](patch/src/test/25506-h-05-approval-is-not-reset-if-the-call-to-ifulfillhelper-fai.sol);
[test/25506-h-05-approval-is-not-reset-if-the-call-to-ifulfillhelper-fai_patch.sol](test/25506-h-05-approval-is-not-reset-if-the-call-to-ifulfillhelper-fai_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_leftover_allowance_takes_1000` (control, original code) | PASS: sink receives 1000 NEXT, bridge balance 0, allowance spent |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `allowance left`; sink 0. Afterwards the user is paid 1000 NEXT, the allowance is 0, and the next 1000 stays in the bridge |
| `test_patched_successfulHelperKeepsUnspentAllowance` (functionality) | PASS: a helper that pulls half keeps a 500 NEXT allowance; the fallback is not also paid |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed bridge. "Go to the fix" stops on `approve(callTo, 0)` in the catch, after the user is paid.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/25506-h-05-approval-is-not-reset-if-the-call-to-ifulfillhelper-fai.md
- Code4rena report: https://code4rena.com/reports/2021-07-connext
