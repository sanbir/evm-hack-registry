# VII Finance — liquidations can be made to revert by an attacker

> **Vulnerability classes:** liquidation-logic · fake-account-substitution · dos-resistance · access-roles

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/61327-liquidations-can-be-made-to-revert-by-an-attacker-through-va_exp.sol](test/61327-liquidations-can-be-made-to-revert-by-an-attacker-through-va_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61327-liquidations-can-be-made-to-revert-by-an-attacker-through-va.md -->
<!-- date: 2025-07 -->

**AuditVault taxonomy** — `lang/solidity` · `platform/cyfrin` · `has/poc` ·
`severity/high` · `sector/lending` · `sector/oracle` ·
genome: `fake-account-substitution` · `liquidation-logic` · `dos-resistance` · `access-roles` · `liquidation-underwater`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — an attacker can force liquidation of their underwater account to revert, so debt cannot be cleared and bad debt accrues in the vault |
| **Protocol** | [VII Finance](https://github.com/kankodu/vii-finance-smart-contracts) — Uniswap position wrappers as EVK collateral |
| **Vulnerable code** | `enableTokenIdAsCollateral` (no balance check) + `normalizedToFull` using `totalSupply` (see #61329); fee theft (#61328) is an alternate path |
| **Bug class** | Liquidation DoS via unowned collateral enable + transfer inflation |
| **Finding** | Cyfrin 2025-07-15 vii-v2.0 · AuditVault #61327 · reporter **Giovanni Di Siena** |
| **Report** | [Cyfrin vii-v2.0](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-07-15-cyfrin-vii-v2.0.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/61327-liquidations-can-be-made-to-revert-by-an-attacker-through-va.md) |
| **Status** | Fixed via #61328/#61329 mitigations; enable-without-balance alone becomes a zero transfer after the fix |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. A borrower can `enableTokenIdAsCollateral` for a `tokenId` they do **not** hold.
2. Liquidation seizes value via `transfer`, which walks **all** enabled tokenIds.
3. `normalizedToFull` multiplies by `totalSupply(tokenId)` even when the sender's
   balance is 0 → tries to transfer a non-zero ERC-6909 amount → **reverts**.
4. Liquidation is permanently blocked; the underwater debt can become bad debt.

The report also documents fee-theft + transfer-inflation combinations; this PoC
reproduces the **minimal** enable-unowned-collateral path from
`test_blockLiquidationsPoC_enableCollateral`.

---

## The vulnerable code

```solidity
function normalizedToFull(uint256 tokenId, uint256 amount, uint256 currentBalance) public view returns (uint256) {
    return Math.mulDiv(amount, totalSupply(tokenId), currentBalance); // @> VULN
}

function enableTokenIdAsCollateral(uint256 tokenId) external {
    // missing: require(balanceOf(msg.sender, tokenId) > 0)
    _enabledTokenIds[msg.sender].push(tokenId);
}
```

**Recommended mitigations (from the report):**

- Decrement `tokensOwed` on partial unwrap (#61328).
- Use sender's tokenId balance in `normalizedToFull` (#61329).
- Consider blocking enable when the sender holds zero ERC-6909 of that tokenId.

---

## Root cause

Liquidation assumes every enabled tokenId is a real claim the violator can
transfer. Enabling unowned ids plus totalSupply-based normalization invents a
transfer amount the account cannot fund, turning a soft zero-value id into a hard
revert that aborts the entire liquidation.

## Preconditions

- Attacker can wrap at least one real position and enable an unowned `tokenId`.
- Attacker borrows against the wrapper collateral and becomes liquidatable.
- Liquidation path calls value-denominated `wrapper.transfer`.

## Attack walkthrough

1. Honest user wraps tokenId1; attacker wraps tokenId2.
2. Attacker enables **both** tokenId1 (balance 0) and tokenId2 as collateral.
3. Attacker borrows; position later becomes liquidatable.
4. Liquidator calls `liquidate` → `transfer` → for tokenId1,
   `normalizedToFull = yield * totalSupply(1) / bal` is non-zero while balance is 0.
5. Transfer reverts with `ERC6909InsufficientBalance`; debt remains.

## Diagrams

```mermaid
flowchart TD
    A["Attacker enables tokenId2 owned + tokenId1 unowned"] --> B["Borrow max debt"]
    B --> C["Position becomes liquidatable"]
    C --> D["Liquidator calls liquidate"]
    D --> E["transfer walks all enabled tokenIds"]
    E --> F["normalizedToFull tokenId1 uses totalSupply"]
    F --> G["amount > 0 but balance = 0"]
    G --> H["ERC6909InsufficientBalance revert"]
    H --> I["Debt uncleared - bad debt accrues"]
```

## Impact

Vault cannot liquidate the engineered position. As collateral value falls further,
bad debt socializes losses onto lenders. Fee-theft variants can also strand
liquidators after a "successful" partial seize (collateral unrecoverable).

## Sources

- [AuditVault finding #61327](https://github.com/Auditware/AuditVault/blob/main/findings/61327-liquidations-can-be-made-to-revert-by-an-attacker-through-va.md)
- [Cyfrin 2025-07-15 vii-v2.0 report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-07-15-cyfrin-vii-v2.0.md)
- Related fixes: [8c6b6cc](https://github.com/kankodu/vii-finance-smart-contracts/commit/8c6b6cca4ed65b22053dc7ffaa0b77d06a160caf), [b7549f2](https://github.com/kankodu/vii-finance-smart-contracts/commit/b7549f2700af133ce98a4d6f19e43c857b5ea78a)

## Fix

**Scale each tokenId transfer by the violator's own ERC-6909 balance.**
`normalizedToFull` now takes the account and multiplies by `balanceOf(user, tokenId)`
instead of `totalSupply(tokenId)`. `transfer` passes `sender`. Storage layout is
unchanged. `enableTokenIdAsCollateral` is unchanged, matching the shipped code:
an unowned id can still be enabled, and it now converts to a zero transfer.

This is the fix VII Finance shipped
([commit b7549f2](https://github.com/kankodu/vii-finance-smart-contracts/commit/b7549f2700af133ce98a4d6f19e43c857b5ea78a)).

```diff
             uint256 tokenId = tokenIdOfOwnerByIndex(sender, i);
-            _transfer(sender, to, tokenId, normalizedToFull(tokenId, amount, currentBalance));
+            _transfer(sender, to, tokenId, normalizedToFull(sender, tokenId, amount, currentBalance));
         }
         return true;
     }

-    function normalizedToFull(uint256 tokenId, uint256 amount, uint256 currentBalance)
+    function normalizedToFull(address user, uint256 tokenId, uint256 amount, uint256 currentBalance)
         public
         view
         returns (uint256)
     {
-        // @audit => multiplying by the total ERC-6909 supply of the specified tokenId is incorrect
-        return Math.mulDiv(amount, totalSupply(tokenId), currentBalance); // @> VULN: totalSupply inflates transfer for unowned/partial tokenIds
-        // FIX: return Math.mulDiv(amount, balanceOfToken[msg.sender][tokenId], currentBalance);
-        //      (zero balance → zero transfer; enable-without-balance becomes harmless)
+        // FIX: full amount is the user's ERC-6909 balance of tokenId, not totalSupply
+        return Math.mulDiv(amount, balanceOf(user, tokenId), currentBalance);
+        // zero balance → zero transfer; enable-without-balance becomes a no-op seize
+        // (VII Finance commit b7549f2)
     }
```

**Why it stops the exploit.** Liquidation still walks both enabled ids and asks
to seize 50 of the attacker's 100 collateral value. For tokenId1 the attacker
holds 0, so `normalizedToFull` returns `50 * 0 / 100 = 0` and the ERC-6909
transfer of 0 succeeds. tokenId2 still moves 50 to the liquidator. `liquidate`
clears the debt of 50. The PoC's `run()` then hits
`require(liquidationReverted, "harm: liquidation must revert")` and reverts,
because the seize completed.

**Provenance.** Cyfrin recommended using the violator's tokenId balance in
`normalizedToFull`, decrementing `tokensOwed` after a partial unwrap
([commit 8c6b6cc](https://github.com/kankodu/vii-finance-smart-contracts/commit/8c6b6cca4ed65b22053dc7ffaa0b77d06a160caf)),
and optionally blocking enable when the sender holds none of that tokenId.
VII Finance shipped the balance-based conversion in b7549f2. Cyfrin verified
that enable-without-balance remains possible and becomes a zero-value transfer.
This PoC's path is that conversion, so the patch applies only b7549f2.
`tokensOwed` is not in this reduction.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61327-liquidations-can-be-made-to-revert-by-an-attacker-through-va.sol](patch/src/test/61327-liquidations-can-be-made-to-revert-by-an-attacker-through-va.sol);
[test/61327-liquidations-can-be-made-to-revert-by-an-attacker-through-va_patch.sol](test/61327-liquidations-can-be-made-to-revert-by-an-attacker-through-va_patch.sol)
runs the same attack against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: liquidation reverts; debt of 50 remains |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `liquidate` seizes 50 of tokenId2 and clears the debt; `run()` reverts with `harm: liquidation must revert` |
| `test_patched_transferAndEnableStillWork` (functionality) | PASS: transfer of 40 succeeds with an unowned id enabled; recipient gets 40 of tokenId1 and 0 of tokenId2 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed wrapper. "Go to the fix" stops on `normalizedToFull` for the
unowned tokenId, which now returns 0.
