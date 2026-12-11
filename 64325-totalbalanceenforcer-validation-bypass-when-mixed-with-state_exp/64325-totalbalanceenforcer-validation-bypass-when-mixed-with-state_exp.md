# MetaMask — TotalBalanceEnforcer validation bypass with state-modifying enforcers

> **Reproduction:** self-contained Foundry PoC (forge-std only) — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64325-totalbalanceenforcer-validation-bypass-when-mixed-with-state.md -->
<!-- date: 2025-09 -->

**AuditVault taxonomy:** lang/solidity · platform/cyfrin · severity/high · sector/wallet · genome: missing-check · wrong-state · variant

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Max-decrease balance constraints silently bypassed; Alice loses 3.3 ETH including a 3 ETH payment that should have reverted |
| **Protocol** | MetaMask Delegation Framework |
| **Bug class** | afterAllHook early-returns when shared BalanceTracker was cleaned by a prior TotalBalance enforcer; later enforcers skip validation after mid-chain state changes |
| **Finding** | Cyfrin Chinmay Farkya · #64325 |
| **Report** | https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-09-01-cyfrin-metamask-TotalBalanceEnforcer-v2.0.md |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/64325-totalbalanceenforcer-validation-bypass-when-mixed-with-state.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

afterAllHook early-returns when shared BalanceTracker was cleaned by a prior TotalBalance enforcer; later enforcers skip validation after mid-chain state changes

**HARM:** Max-decrease balance constraints silently bypassed; Alice loses 3.3 ETH including a 3 ETH payment that should have reverted

---

## Root cause

afterAllHook early-returns when shared BalanceTracker was cleaned by a prior TotalBalance enforcer; later enforcers skip validation after mid-chain state changes

## Preconditions

Protocol-specific setup as described in the original finding (roles / managers / pending state in place).

## Attack walkthrough

See the synthetic `test/64325-totalbalanceenforcer-validation-bypass-when-mixed-with-state.sol` and the Playground story beats. The `@> VULN` marker sits on the blamed executable line.

## Diagrams

```mermaid
sequenceDiagram
    participant Al as Alice TotalBalance
    participant Bo as Bob Payment
    participant Da as Dave TotalBalance
    Al->>Al: afterAll validate and delete tracker
    Bo->>Bo: transfer 3 ETH mid afterAll
    Da->>Da: early return tracker empty
    Note over Da: final decrease 3.3 ETH never checked
```

## Impact

Max-decrease balance constraints silently bypassed; Alice loses 3.3 ETH including a 3 ETH payment that should have reverted

## Fix

**Count the pending TotalBalance enforcers and validate only on the last afterAllHook.**
`BalanceTracker` gets a `validationRemaining` counter: every `beforeAllHook` increments it, every
`afterAllHook` decrements it and returns while it is still above zero. Only the last enforcer on
the shared key validates and deletes the tracker. The new field is appended to the end of the
struct; no function signature changes. This is the counter MetaMask added in
[delegation-framework PR 144](https://github.com/MetaMask/delegation-framework/pull/144/commits/906027ccb12dea6e0f32527bbff64f3b89c71881).

```diff
     uint256 balanceBefore;
     uint256 expectedIncrease;
     uint256 expectedDecrease;
+    uint256 validationRemaining; // FIX: TotalBalance enforcers still to run afterAllHook on this key
 }
@@
         t.expectedDecrease += maxDecrease;
+        t.validationRemaining++; // FIX: one more enforcer must reach afterAllHook
     }
@@
     function afterAllHook(bytes32 hashKey, address recipient) public {
+        balanceTracker[hashKey].validationRemaining--;
+
+        // FIX: only the LAST TotalBalanceEnforcer sharing this key validates,
+        // so the check sees every balance change made before it, including
+        // transfers by state-modifying enforcers that ran mid-chain.
+        if (balanceTracker[hashKey].validationRemaining > 0) return;
         BalanceTracker memory balanceTracker_ = balanceTracker[hashKey];
 
-        // Early return when tracker already cleaned by a prior
-        // TotalBalanceEnforcer in the same chain. Subsequent enforcers skip
-        // validation even after a state-modifying enforcer changed balances.
-        // FIX: track validationsRemaining; only delete when count hits 0.
-        if (balanceTracker_.expectedIncrease == 0 && balanceTracker_.expectedDecrease == 0) return; // @> VULN: early return bypass
-
         uint256 balanceAfter = recipient.balance;
         uint256 balanceBefore = balanceTracker_.balanceBefore;
@@
-        // Cleanup after first validation — leaves later enforcers blind.
+        // Cleanup after the last validation.
         delete balanceTracker[hashKey];
```

**Why it stops the exploit.** The attack relies on Alice's enforcer validating first (0.3 ETH
decrease, within limits) and deleting the tracker, so that Dave's enforcer, which runs after Bob's
3 ETH payment, finds an empty tracker and returns. With the counter, Alice's `afterAllHook` only
takes `validationRemaining` from 2 to 1 and returns without validating or deleting. Dave's hook
takes it to 0 and validates the final balance: 10 ETH down to 6.7 ETH, a 3.3 ETH decrease against
the 1.5 ETH the two caveats allow. It reverts with `TotalBalance: decrease exceeded`, which rolls
back the payment and the primary transfer: Bob receives nothing and Alice keeps her 10 ETH.

**Provenance.** Cyfrin recommended a `validationsRemaining` countdown in `BalanceTracker`.
MetaMask's commit 906027c in PR 144 implements it in `ERC20TotalBalanceChangeEnforcer`
(increment in `beforeAllHook`; decrement, return while > 0, then validate and delete in
`afterAllHook`). The merged PR also renamed the enforcers to `*MultiOperationIncreaseBalanceEnforcer`
and removed decrease limits; `NativeTokenMultiOperationIncreaseBalanceEnforcer` on `main` keeps the
same counter. The patch adopts only the counter, applied to this PoC's reduced native-token
enforcer; the decrease limits stay as in the PoC. As in the shipped fix, the limits of all
enforcers on one key are summed (here 1 + 0.5 = 1.5 ETH) and checked once.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64325-totalbalanceenforcer-validation-bypass-when-mixed-with-state.sol](patch/src/test/64325-totalbalanceenforcer-validation-bypass-when-mixed-with-state.sol);
[test/64325-totalbalanceenforcer-validation-bypass-when-mixed-with-state_patch.sol](test/64325-totalbalanceenforcer-validation-bypass-when-mixed-with-state_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: chain executes, Bob gets 3 ETH, Alice loses 3.3 ETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `TotalBalance: decrease exceeded`; Bob 0 ETH, sink 0 ETH, chain not executed, tracker empty |
| `test_patched_chainWithinLimitsSucceeds` (functionality) | PASS: 0.3 ETH primary + 1.2 ETH payment = 1.5 ETH decrease completes, Bob paid, tracker cleared |
| `test_patched_midChainPaymentOverLimitReverts` (functionality) | PASS: a mid-chain payment 1 wei over the summed limit is caught by the last enforcer |
| `test_patched_singleEnforcerStillValidates` (functionality) | PASS: a lone enforcer allows a 1 ETH decrease and rejects 1.1 ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed enforcer. "Go to the fix" stops on Dave's `afterAllHook`, which now
runs the balance check instead of returning early.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/64325-totalbalanceenforcer-validation-bypass-when-mixed-with-state.md)
- Report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-09-01-cyfrin-metamask-TotalBalanceEnforcer-v2.0.md
- Reduced source provenance: MetaMask delegation framework NativeTokenTotalBalanceChangeEnforcer afterAllHook
