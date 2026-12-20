# Persistence: empty funds list locks 100 of Alice's LST

> **Vulnerability classes:** vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53505-prst-5-user-can-lock-and-stake-arbitrary-amount-of-tokens-wi.md -->
<!-- date: 2024-01 -->

## Key info

| | |
|---|---|
| **Protocol** | Persistence |
| **Finding** | Hexens PRST-5, AuditVault 53505 |
| **Vulnerable code** | `Locker.lockLstAsset` |
| **Harm** | Bob locks 100 with an empty funds list and joinPool pays him Alice's 100 LST. The fixed locker reverts and her 100 stays. |
| **Chain** | local synthetic |

## TL;DR

The amount check runs only when `funds` contains the denom. An empty list skips it, then the lock balance still increases. `joinPool` pays that credit from the tokens Alice deposited.

## The vulnerable code

```solidity
        // @> VULN: lock credit increases even when funds contained no matching coin
        locked_amount = locked_amount + asset.amount;
```

## Root cause

Nothing requires that the funds loop actually matched the denom before the credit is stored.

## Preconditions

Alice has locked 100 ux and the contract holds those tokens. Bob can call lock with an empty coin list.

## Attack walkthrough

1. Alice locks 100 and pays 100 LST. See [output.txt](output.txt).
2. The credit line runs for her paying call.
3. Bob locks 100 with an empty funds array. No tokens move.
4. Bob's lock record is 100.
5. `joinPool` transfers 100 to Bob.
6. The locker balance is 0 and Alice's credit is still 100. The fixed path reverts the unpaid lock.

## Diagrams

```mermaid
flowchart TD
    A["Alice pays 100 into the locker"] --> B["Bob locks 100 with no coins"]
    B["Bob locks 100 with no coins"] --> C["Credit increases anyway"]
    C["Credit increases anyway"] --> D["joinPool pays Bob"]
    D["joinPool pays Bob"] --> E["Alice's 100 is gone"]
```

## Impact

Alice loses 100 LST. Bob paid nothing. The fixed locker reverts unless a matching coin was pulled.

## Remediation

Require that a coin of the locked denom was received for the full amount before increasing the lock balance.

## Fix

**Require the locked denom to be paid before crediting the lock.** `lockLstAsset` now rejects any `funds` entry that is not the locked denom, and after the loop it reverts `InvalidAmount` unless a matching coin was pulled. Storage layout and the external interface stay the same; `requirePaid` remains on the contract but no longer gates the credit. This is the fix Persistence shipped in [dexter_core commit 94120bc](https://github.com/persistenceOne/dexter_core/commit/94120bc1dfa9d4697701013b04518425af21d227): `cw_utils::must_pay(&info, denom)` plus an exact-amount check.

```diff
                 require(lst.transferFrom(user, address(this), asset.amount), "pay");
                 matched = true;
+            } else {
+                // FIX: must_pay accepts only the locked denom
+                revert InvalidAmount();
             }
         }
-        if (requirePaid) {
-            if (!matched) revert InvalidAmount();
-        }
-        // @> VULN: lock credit increases even when funds contained no matching coin
+        // FIX: credit only after the locked denom was actually pulled
+        if (!matched) revert InvalidAmount();
         locked_amount = locked_amount + asset.amount;
```

**Why it stops the exploit.** The unpaid lock used an empty `funds` list, so the old loop never compared amounts and still added 100 to the caller's lock record. The patched function sees `matched == false` and reverts `InvalidAmount` before that write. `joinPool` is never reached, the caller holds 0 LST, and the locker still holds Alice's 100.

**Provenance.** Hexens recommended requiring the locked token on the call. Persistence implemented that as `must_pay`, which also rejects a different denom — the second bypass named in the finding. Hexens' public report names pstake-native commit `f05ded7` as the fix commit; that commit does not touch `superfluid_lp`. The CosmWasm payment is modeled here as the `funds` list plus `transferFrom`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/53505-prst-5-user-can-lock-and-stake-arbitrary-amount-of-tokens-wi.sol](patch/src/test/53505-prst-5-user-can-lock-and-stake-arbitrary-amount-of-tokens-wi.sol); [test/53505-prst-5-user-can-lock-and-stake-arbitrary-amount-of-tokens-wi_patch.sol](test/53505-prst-5-user-can-lock-and-stake-arbitrary-amount-of-tokens-wi_patch.sol) runs the same `Exploit` against it.

```bash
cd 53505-prst-5-user-can-lock-and-stake-arbitrary-amount-of-tokens-wi_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_empty_funds_locks_100_and_stakes_alices_tokens` (control, original code) | PASS: stolen 100 LST, locker emptied |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `InvalidAmount`; locker keeps 100, caller holds 0, Alice's lock stays 100 |
| `test_patched_lockAndJoinPoolStillWork` (honest lock and join) | PASS: matching funds credit 100, `joinPool` returns 100 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed locker. "Go to the fix" stops on the `matched` check that now reverts Bob's unpaid lock.

## How to reproduce

```bash
cd 53505-prst-5-user-can-lock-and-stake-arbitrary-amount-of-tokens-wi_exp
forge test -vv
```
