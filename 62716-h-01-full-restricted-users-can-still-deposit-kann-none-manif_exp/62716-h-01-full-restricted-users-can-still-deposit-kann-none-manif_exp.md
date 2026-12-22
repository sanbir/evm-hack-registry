# ManifestFinance: A FULL_RESTRICTED (blacklisted/sanctioned) caller successfully deposits and mints 1000e18 

> **Vulnerability classes:** vuln/unfair-mint
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62716-h-01-full-restricted-users-can-still-deposit-kann-none-manif.md -->

## Root cause

A FULL_RESTRICTED (blacklisted/sanctioned) caller successfully deposits and mints 1000e18 vault shares to a clean receiver they control — a deposit that must revert with OperationNotAllowed instead succeeds, bypassing the compliance restriction; the fixed variant (caller-side FULL check) correctly reverts.

```solidity

    // ── VERBATIM from the finding ────────────────────────────────────────────
    function _update(address from, address to, uint256 value) internal override {
        if (hasRole(FULL_RESTRICTED_STAKER_ROLE, from) && to != address(0)) { // @> only `from`/`to` are gated; the mint path passes from=address(0), so a FULL_RESTRICTED msg.sender/caller is never checked → bypass
            revert OperationNotAllowed();
        }
```

## Why it's exploitable here

A FULL_RESTRICTED (blacklisted/sanctioned) caller successfully deposits and mints 1000e18 vault shares to a clean receiver they control — a deposit that must revert with OperationNotAllowed instead succeeds, bypassing the compliance restriction; the fixed variant (caller-side FULL check) correctly reverts.

## Attack path

```mermaid
flowchart TD
  S0["Mock underlying token"]
  S1["Test helper grants roles"]
  S2["Total supply accessor"]
  S3["Read sender balance"]
  S4["Store vault asset"]
  H["A FULL_RESTRICTED (blacklisted/sanctioned) caller successfully deposit"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L42** — Mock underlying token: Setup: declares the mock ERC20 that acts as the vault's underlying asset for the deposit test.
2. **L93** — Test helper grants roles: Setup: test-only helper used to grant compliance roles like `FULL_RESTRICTED_STAKER_ROLE` to an account.
3. **L118** — Total supply accessor: Setup: standard `totalSupply()` view returning the vault's minted share count.
4. **L134** — Read sender balance: Reads the `from` account's token balance inside the transfer/burn path before moving value.
5. **L169** — Store vault asset: Setup: the vault records its underlying asset address during construction.
6. **L194** — Deposit entry point: The `_deposit` core pulls assets from the caller and mints shares to the receiver — where the restriction should be enforced.
7. **L228** — Restriction checks wrong party: Root cause: the guard only blocks a restricted `from`, but a deposit mints (from is zero), so a sanctioned caller bypasses the compliance check and mints shares.

## Fix

**Reject a FULL_RESTRICTED caller in the vault's deposit check.** `Vault._deposit()` now also
reverts with `OperationNotAllowed` when the caller (`msg.sender`) holds
`FULL_RESTRICTED_STAKER_ROLE`. It is one condition added to the existing check; the storage
layout, the external interface and the `_update` override are unchanged.

```diff
     function _deposit(address caller, address receiver, uint256 assets, uint256 shares) internal override {
-        if (hasRole(SOFT_RESTRICTED_STAKER_ROLE, caller) || hasRole(SOFT_RESTRICTED_STAKER_ROLE, receiver)) {
+        if (hasRole(SOFT_RESTRICTED_STAKER_ROLE, caller) || hasRole(SOFT_RESTRICTED_STAKER_ROLE, receiver) || hasRole(FULL_RESTRICTED_STAKER_ROLE, caller)) {
             revert OperationNotAllowed();
         }
         super._deposit(caller, receiver, assets, shares);
```

**Why it stops the exploit.** `_mint` calls `_update(address(0), receiver, …)`, so the
FULL_RESTRICTED gate in `_update` only ever sees the zero address and the clean receiver, never
the caller. The deposit path now checks the caller itself: the blacklisted `Exploit` asks for a
1000e18 deposit to the clean `0x…2222`, `_deposit` reverts with `OperationNotAllowed()` before any
asset is pulled, and the revert unwinds the whole `run()`. No shares are minted, and the
BYPASS-SHARE marker at the sink stays at 0 (1000e18 on the original code). A FULL_RESTRICTED
receiver is still rejected by `_update`, as before.

**Provenance.** Derived. The Kann report's H-01 has no Recommendation section; it says the deposit
flow "fails to check if the msg.sender is restricted role", and the team response is only "Fixed."
([report](https://github.com/Kann-Audits/Kann-Audits/blob/main/reports/md-format/ManifestFinance-security-review_2025-08-26.md)).
No fix commit is public. The patch adds exactly the missing caller check, in the vault's existing
`_deposit` override next to its SOFT_RESTRICTED checks; it is the same caller-side check the PoC's
`VaultFixed` control uses.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62716-h-01-full-restricted-users-can-still-deposit-kann-none-manif.sol](patch/src/test/62716-h-01-full-restricted-users-can-still-deposit-kann-none-manif.sol);
[test/62716-h-01-full-restricted-users-can-still-deposit-kann-none-manif_patch.sol](test/62716-h-01-full-restricted-users-can-still-deposit-kann-none-manif_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_fullRestrictedCallerBypassesDepositRestriction` (control, original code) | PASS: the blacklisted caller mints 1000e18 shares to the clean receiver |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `OperationNotAllowed()`; 0 shares minted, sink marker 0 |
| `test_patched_restrictedCallerCannotDepositToCleanReceiver` | PASS: the deposit reverts; the caller keeps its 1000e18, the receiver gets 0 shares |
| `test_patched_honestDepositStillWorks` (functionality) | PASS: clean users deposit 1000e18 and 500e18 (to themselves or another clean address), shares 1:1, total supply 1500e18 |
| `test_patched_existingRestrictionsStillApply` (functionality) | PASS: SOFT_RESTRICTED caller or receiver and a FULL_RESTRICTED receiver are still rejected |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `_deposit` check that now
rejects the restricted caller.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62716-h-01-full-restricted-users-can-still-deposit-kann-none-manif_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A FULL_RESTRICTED (blacklisted/sanctioned) caller successfully deposits and mints 1000e18 vault shares to a clean receiver they control — a **. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
