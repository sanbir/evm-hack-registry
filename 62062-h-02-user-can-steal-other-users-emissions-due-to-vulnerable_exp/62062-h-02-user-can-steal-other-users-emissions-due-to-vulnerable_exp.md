# Blend v2 — Steal other users' emissions via vulnerable claim

> **Vulnerability classes:** reward-theft · lockup · missing emission checkpoint
>
> **Reproduction:** self-contained Foundry PoC (Solidity reduction of Soroban backstop
> emissions accounting) with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62062-h-02-user-can-steal-other-users-emissions-due-to-vulnerable.md -->
<!-- date: 2025-02 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — claim-to-third-party deposits shares without emission init → inflated claim steals inventory |
| **Protocol** | [Blend](https://blend.capital/) v2 — backstop emissions |
| **Vulnerable code** | `execute_claim` adds shares to `to` without `update_emissions(to)` |
| **Finding** | Code4rena — 2025-02-blend · #62062 · [H-02] · reporter **oakcobalt** |
| **Report** | [code4rena.com/reports/2025-02-blend-v2-audit-certora-formal-verification](https://code4rena.com/reports/2025-02-blend-v2-audit-certora-formal-verification) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/62062-h-02-user-can-steal-other-users-emissions-due-to-vulnerable.md) |
| **Compiler** | `^0.8.24` (PoC synthetic; original is Soroban/Rust) |

## TL;DR

1. `execute_claim` can deposit exchanged backstop LP to a different `to` address.
2. It updates `to`'s share balance **without** `update_emissions(to)`.
3. A fresh `to` later claims with default index 0 while holding shares → accrues full historical index.
4. Stolen inventory leaves other users unable to claim.

## The vulnerable code

```solidity
// Deposit LP tokens into pool backstop
let to_mint = pool_balance.convert_to_shares(deposit_amount);
pool_balance.deposit(deposit_amount, to_mint);
// @audit missing update_emissions(to)
user_balance.add_shares(to_mint); // @> VULN
```

## Root cause

Share balance and emission index must be checkpointed atomically. Skipping the checkpoint on the deposit recipient leaves them able to claim unearned historical emissions.

## Diagrams

```mermaid
sequenceDiagram
    participant A as userA
    participant C as addressC
    participant B as Backstop
    participant V as userB
    A->>B: execute_claim(to=addressC)
    Note over B: shares to C without update_emissions(C)
    C->>B: claim_to_wallet (index default 0)
    Note over B: inflated accrual drains inventory
    V->>B: claim - reverts insufficient inventory
```

## Impact

Direct theft of other depositors' emissions budget; victim claims fail for lack of inventory.

## Sources

- AuditVault: https://github.com/Auditware/AuditVault/blob/main/findings/62062-h-02-user-can-steal-other-users-emissions-due-to-vulnerable.md
- Report: https://code4rena.com/reports/2025-02-blend-v2-audit-certora-formal-verification
- Repo@commit: code-423n4/2025-02-blend@f23b3260763488f365ef6a95bfb139c95b0ed0f9 `blend-contracts-v2/backstop/src/emissions/claim.rs`

Taxonomy: `[[direct-drain]]` · `[[lockup]]` · `severity/high` · `sector/lending`

## Fix

**Deposit claimed backstop shares to `from`, not a third-party `to`.** `execute_claim` now credits the minted LP shares to `from`. `from` was already checkpointed by `update_emissions(from)`, so a fresh third-party address never receives shares with a missing emission index. The `to` argument stays on this reduction's signature so existing callers keep the same selector. Storage layout is unchanged. This is the fix Blend shipped ([commit 77373e3](https://github.com/blend-capital/blend-contracts-v2/commit/77373e35f8fd91408df9a3f79d1e4443c13e8f4a)): `claim.rs` now loads and stores the user balance for `from`.

```diff
-        UserBalance storage ub = users[to];
-        // FIX: update_emissions(to); before add_shares
-        ub.shares += to_mint; // @> VULN: to's balance updated without update_emissions(to) — emis data not synced/initialized
+        // Protocol fix 77373e3: claimed LP is deposited to `from`, not a third-party `to`.
+        UserBalance storage ub = users[from];
+        ub.shares += to_mint;
```

**Why it stops the exploit.** The run still calls `execute_claim(userA, addressC)` after the same setup. The 100e18 minted shares are written to userA, who already has emission data. addressC still has 0 shares, so `require(userShares(addressC) == 100e18)` reverts with `addrC shares`. The second claim from addressC never runs, the exploit holds 0 BLND, and userB can still claim the fair 100e18.

**Provenance.** The auditor recommended calling `update_emissions(to)` before adding shares when `from != to`. Blend instead removed the `to` recipient in commit 77373e3. This patch adopts only that deposit-to-`from` change. The rest of the emissions rewrite in that commit is left out. The `to` argument remains on the Solidity signature so the PoC's `execute_claim(from, to)` call still compiles.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/62062-h-02-user-can-steal-other-users-emissions-due-to-vulnerable.sol](patch/src/test/62062-h-02-user-can-steal-other-users-emissions-due-to-vulnerable.sol); [test/62062-h-02-user-can-steal-other-users-emissions-due-to-vulnerable_patch.sol](test/62062-h-02-user-can-steal-other-users-emissions-due-to-vulnerable_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_claimWithoutUpdateStealsEmissions` (control, original code) | PASS: inflated claim takes 200e18; userB cannot claim |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `addrC shares`; addressC shares 0; userB claims 100e18; exploit BLND 0 |
| `test_patched_honestClaimRestakesAndVictimCanClaim` (functionality) | PASS: userA restakes to 200e18 shares; userB claims 100e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed Backstop. "Go to the fix" stops on the share write that now credits `from`.

