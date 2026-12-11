# Radius Technology: Expired auth tokens are pruned from the custom group ledger but never burned from the auth

> **Vulnerability classes:** vuln/locked-funds · vuln/access-control
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62866-expired-token-groups-not-synchronized-with-erc1155-balance-t.md -->

## Root cause

Expired auth tokens are pruned from the custom group ledger but never burned from the authoritative ERC1155 balance, so 50 phantom expired tokens remain transferable and are moved to the sink (should have been destroyed).

```solidity
        }
        // If any expired groups were removed, emit an event with the total amount of expired tokens
        if (expiredAmount > 0) {
            emit ExpiredTokensBurned(account, id, expiredAmount); // @> removes expired records and emits "burned", but NEVER burns the underlying ERC1155 balance -> phantom balance stays transferable
        }
    }
```

## Why it's exploitable here

Expired auth tokens are pruned from the custom group ledger but never burned from the authoritative ERC1155 balance, so 50 phantom expired tokens remain transferable and are moved to the sink (should have been destroyed).

## Attack path

```mermaid
flowchart TD
  S0["ERC1155 approval setter"]
  S1["Guard transfer against balance"]
  S2["Real burn function exists"]
  S3["Load account's token groups"]
  S4["Init expired-amount accumulator"]
  H["Expired auth tokens are pruned from the custom group ledger but never "]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x8ea53755a6…`:

1. **L57** — ERC1155 approval setter: Setup: standard `setApprovalForAll` on the ERC1155 auth-token contract.
2. **L73** — Guard transfer against balance: Checks the sender holds enough ERC1155 balance — the authoritative ledger that the expiry logic fails to update.
3. **L91** — Real burn function exists: `_burn` actually reduces ERC1155 balance — the call the expiry path should make but never does.
4. **L125** — Load account's token groups: Reads the custom per-account `_group` ledger that tracks token batches and their expiry timestamps.
5. **L139** — Init expired-amount accumulator: Starts `expiredAmount`, the counter summing how many tokens across the groups have expired.
6. **L156** — Some tokens have expired: Branch taken when `expiredAmount > 0` after expired entries are pruned from the group ledger.
7. **L157** — Emits burn event without burning: Root cause: only emits `ExpiredTokensBurned` — it prunes the group ledger but never calls `_burn`, so phantom expired tokens stay transferable.

## Fix

**Burn the expired tokens from the ERC1155 balance when pruning.** `_pruneGroups` now calls
`_burn(account, id, expiredAmount)` before it emits `ExpiredTokensBurned`, so the ERC1155
balance drops by exactly the amount removed from the expiry ledger. Nothing else changes: no
storage, no new functions, same external interface. This is the fix EVMAuth shipped
([evmauth-core PR #39](https://github.com/evmauth/evmauth-core/pull/39), merge commit
[54a99e3](https://github.com/evmauth/evmauth-core/commit/54a99e37f154844c6c4140f3ad1ed4ad14d7b474)).

```diff
         // If any expired groups were removed, emit an event with the total amount of expired tokens
         if (expiredAmount > 0) {
-            emit ExpiredTokensBurned(account, id, expiredAmount); // @> removes expired records and emits "burned", but NEVER burns the underlying ERC1155 balance -> phantom balance stays transferable
+            _burn(account, id, expiredAmount); // FIX: burn the expired tokens from the ERC1155 balance as well
+            emit ExpiredTokensBurned(account, id, expiredAmount);
         }
     }
```

**Why it stops the exploit.** The attack relies on `prune` emptying the expiry ledger while the
authoritative ERC1155 balance keeps the 100 expired tokens, which `safeTransferFrom` then settles
against. With the fix, `prune` burns those 100 tokens, so both ledgers read 0. The transfer of 50
tokens to the sink fails the balance check with `ERC1155InsufficientBalance(holder, 0, 50, 1)`, the
run is rolled back, and the sink ends with 0 tokens instead of 50. Tokens that have not expired
are not touched: pruning burns only the expired groups.

**Provenance.** Trail of Bits (TOB-RADIUS-2) recommended calling the parent burn function from
`_pruneGroups`. EVMAuth did that in PR #39, the commit Trail of Bits' fix review lists as resolving
the issue: `pruneBalanceRecords` calls a `_burnPrunedTokens` hook when `expiredAmount > 0`, and
`EVMAuth1155` implements the hook as `super._update(account, address(0), ids, values)`, an ERC1155
burn. This PoC has a single contract instead of the hook hierarchy, so the patch calls the
equivalent `_burn` directly at the same point, before the event. (An earlier EVMAuth change,
[PR #19](https://github.com/evmauth/evmauth-core/pull/19), handled the same desync by burning the
expired amount inside `_update` before each transfer; Trail of Bits' fix review credits the PR #39
version, which this patch follows.)

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62866-expired-token-groups-not-synchronized-with-erc1155-balance-t.sol](patch/src/test/62866-expired-token-groups-not-synchronized-with-erc1155-balance-t.sol);
[test/62866-expired-token-groups-not-synchronized-with-erc1155-balance-t_patch.sol](test/62866-expired-token-groups-not-synchronized-with-erc1155-balance-t_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_expiredTokensRemainTransferable` (control, original code) | PASS: after prune the group ledger reads 0 but the ERC1155 balance still 100; 50 expired tokens reach the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ERC1155InsufficientBalance(exploit, 0, 50, 1)`; sink holds 0 tokens and 0 EXPIRED-AUTH |
| `test_patched_pruneBurnsExpiredBalance` (the finding's 60 s TTL scenario) | PASS: prune emits a 100-token burn, both ledgers read 0, the 50-token transfer to Bob reverts |
| `test_patched_validTokensStillTransferable` (functionality) | PASS: of 100 expiring + 40 long-lived tokens, prune after expiry burns only the 100; the 40 transfer normally, 41 revert |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the new `_burn` call in `_pruneGroups`.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62866-expired-token-groups-not-synchronized-with-erc1155-balance-t_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **Expired auth tokens are pruned from the custom group ledger but never burned from the authoritative ERC1155 balance, so 50 phantom expired t**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
