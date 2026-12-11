# Ruyui — a shop purchase without signup mints 100 CREDIT for 0

> **Vulnerability classes:** vuln/access-control/missing-check · vuln/logic/missing-validation

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/64703-h-01-it-is-possible-to-purchase-in-game-items-without-signin_exp.sol](test/64703-h-01-it-is-possible-to-purchase-in-game-items-without-signin_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64703-h-01-it-is-possible-to-purchase-in-game-items-without-signin.md -->
<!-- date: 2026-01 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a caller who never signed up receives the item and **100 CREDIT** for **0** |
| **Protocol** | Roots of Embervault, Ruyui shop |
| **Vulnerable code** | `purchaseShopItem` updates `userShopItemPurchases` and mints credit with no `hasSignedUp` check |
| **Bug class** | Purchase does not require signup |
| **Finding** | Shieldify — Roots of Embervault / Ruyui, January 2026 · id 64703, H-01 |
| **Report** | [Ruyui security review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/RootsofEmbervault-Ruyui-Security-Review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/64703-h-01-it-is-possible-to-purchase-in-game-items-without-signin.md) |
| **Status** | Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`purchaseShopItem` assumes the caller already signed up. It does not check `hasSignedUp`. A caller who never signed up, and who pays nothing, still gets item 1 recorded and **100 CREDIT** minted.

Control requires `hasSignedUp`. The same purchase reverts. After `signUp()`, the purchase mints the 100 CREDIT.

## The vulnerable code

```solidity
function purchaseShopItem(uint256 itemId) external {
    // @> VULN: no hasSignedUp check
    userShopItemPurchases[msg.sender][itemId] += 1;
    credit.mint(msg.sender, CREDIT_OUT);
}
```

The fix is `require(hasSignedUp[msg.sender], "signup")` before those writes.

## Root cause

Signup is what records the user and the referee. The purchase path updates per-user item state and pays credit as if that had already happened. Skipping it grants the item and the credit without the signup fee and without a referee.

## Preconditions

- `hasSignedUp` for the caller is false.
- The caller sends no value.

## Attack walkthrough

1. Confirm the caller has not signed up.
2. Call `purchaseShopItem(1)`.
3. The item counter becomes 1 and the shop mints 100 CREDIT.
4. The caller's credit balance is 100. `hasSignedUp` is still false.

Control reverts with `signup` until `signUp()` is called. The signed-up purchase then mints 100 CREDIT.

## Diagrams

```mermaid
flowchart TD
  A["Caller has not signed up and pays 0"] --> B["purchaseShopItem writes the item counter"]
  B --> C["The shop mints 100 CREDIT"]
  C --> D["The caller holds the item and 100 CREDIT"]
  D --> E["hasSignedUp is still false"]
```

## Impact

The caller receives item 1 and **100 CREDIT** without signing up and without paying. The referee who would have been set at signup is never paid.

## Remediation

Require `hasSignedUp(msg.sender)` at the start of `purchaseShopItem` and `purchaseBattlePass`.

## Fix

**Require signup before a shop purchase.** `purchaseShopItem` now begins with
`require(hasSignedUp[msg.sender], "Has not signed up yet")`. The check takes the place of the
`VULN` comment line, so no other line moves. Nothing else changes: the storage layout, the
interface, `signUp` and the mint of `CREDIT_OUT` stay as they were.

```diff
     function purchaseShopItem(uint256 itemId) external {
-        // @> VULN: the purchase does not require signup, so the caller is credited for 0
+        require(hasSignedUp[msg.sender], "Has not signed up yet"); // FIX: only signed-up users can purchase
         userShopItemPurchases[msg.sender][itemId] += 1;
         credit.mint(msg.sender, CREDIT_OUT);
     }
```

**Why it stops the exploit.** The attack is one call: `purchaseShopItem(1)` from an account that
never called `signUp()`. With the fix that call reverts with `Has not signed up yet` before any
state is written. The revert rolls back all of `run()`, so no item is recorded and the buyer holds
0 CREDIT instead of 100. A caller who has signed up buys as before.

**Provenance.** Shieldify's recommendation for H-01 is
`require(hasSignedUp(msg.sender), "Has not signed up yet")` at the start of `purchaseShopItem()` and
`purchaseBattlePass()`. The team marked the finding Fixed and the
[report](https://github.com/shieldify-security/audits-portfolio-md/blob/main/RootsofEmbervault-Ruyui-Security-Review.md)
names a fixes-review commit (`42d3b62`), but the RuyuiMarketPlace repository is not public, so
the shipped code could not be checked. The PoC's `Shop` has no `purchaseBattlePass` and stores
`hasSignedUp` as a public mapping, so the check is written `hasSignedUp[msg.sender]` in the one
purchase function. The message is the recommendation's.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64703-h-01-it-is-possible-to-purchase-in-game-items-without-signin.sol](patch/src/test/64703-h-01-it-is-possible-to-purchase-in-game-items-without-signin.sol);
[test/64703-h-01-it-is-possible-to-purchase-in-game-items-without-signin_patch.sol](test/64703-h-01-it-is-possible-to-purchase-in-game-items-without-signin_patch.sol)
runs the same `Exploit` against it.

```bash
cd evm-hack-registry/64703-h-01-it-is-possible-to-purchase-in-game-items-without-signin_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_purchase_without_signup_mints_credit` (control, original code) | PASS: the unsigned buyer pays 0, item 1 is recorded and 100 CREDIT is minted |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Has not signed up yet`; the buyer holds 0 CREDIT and no item is recorded |
| `test_patched_signedUpPurchaseStillWorks` (functionality) | PASS: a signed-up user buys item 1 twice and item 2 once for 300 CREDIT; an unsigned account is refused, then buys normally after `signUp()` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed shop. "Go to the fix" stops on the signup check that now reverts,
before the item counter or the mint.

## Sources

- [AuditVault finding 64703](https://github.com/Auditware/AuditVault/blob/main/findings/64703-h-01-it-is-possible-to-purchase-in-game-items-without-signin.md)
- [Shieldify Ruyui review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/RootsofEmbervault-Ruyui-Security-Review.md)

### Taxonomy

- `severity/high`
- `sector/gaming`
- `platform/shieldify`
