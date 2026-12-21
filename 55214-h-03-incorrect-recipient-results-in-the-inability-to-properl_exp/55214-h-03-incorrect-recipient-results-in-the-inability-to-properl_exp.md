# Burve — island shares are minted to the user, so redeem cannot burn them

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55214-h-03-incorrect-recipient-results-in-the-inability-to-properl.md -->
<!-- date: 2025-01 -->

## Key info

| | |
|---|---|
| **Protocol** | Burve |
| **Finding** | Pashov Audit Group H-03, AuditVault 55214 |
| **Vulnerable code** | island `mint` recipient on the zero tick range |
| **Harm** | 1000 underlying stuck in the island. Burve redeem reverts. Minting to the Burve pays 1000. |
| **Chain** | local synthetic |

## TL;DR

The zero tick range is the island range. `mint` sends island shares to `recipient`. Uniswap V3 ranges correctly mint to `address(this)`. `redeem` burns shares from the Burve, which holds none, so the burn reverts and the 1000 underlying stays in the island. The user holds the island shares but cannot withdraw through Burve. A Burve that mints to itself holds the shares, and `redeem` pays the 1000 underlying back.

## The vulnerable code

```solidity
if (range.lower == 0 && range.upper == 0) {
    uint256 mintShares = liq;
    address shareTo = mintToSelf ? address(this) : recipient;
    // @> VULN: island shares are minted to the user; redeem burns this contract, which has none
    island.mint(mintShares, shareTo);
} else {
    island.mint(liq, address(this));
}
```

The recommended change is `island.mint(mintShares, address(this))`.

## Root cause

The island branch uses the user as the share recipient, while every later burn assumes the Burve is the holder. The shares and the burn target disagree, so the underlying cannot move back out through `redeem`.

## Preconditions

The minted range is `(0, 0)`. The user transfers 1000 underlying in. Redeem burns `address(this)` on the island, not the user.

## Attack walkthrough

1. `mint` on range `(0, 0)` for 1000 pulls the underlying into the island and credits the shares to the user.
2. The Burve's island balance is 0.
3. `redeem(1000)` calls `island.burn(burve, 1000)` and reverts.
4. The island still holds 1000.
5. The control Burve mints to itself and `redeem` pays 1000 underlying to the user.

## Diagrams

```mermaid
flowchart TD
    A["Mint 1000 on the island range"] --> B["VULN: shares go to the user"]
    B --> C["1000 underlying sits in the island"]
    C --> D["Redeem burns the Burve and reverts"]
    D --> E["Control mints to the Burve and pays 1000"]
```

## Impact

The 1000 underlying cannot be withdrawn by the Burve redeem path. The shares sit on the user, so a direct island burn would return the assets but would leave the Burve position outstanding. Minting the shares to the Burve makes redeem pay the 1000.

## Remediation

Mint island shares to `address(this)`, matching the Uniswap V3 branch.

## Fix

**Mint island shares to the Burve so redeem can burn them.** The zero-tick branch of `mint` now passes `address(this)` to `island.mint`, the same recipient the other branch already uses. Nothing else changes: the `mint` and `redeem` arguments stay the same, and no state variables move. This is the recipient change Burve shipped in [e89ebff](https://github.com/itos-finance/Burve/commit/e89ebff2c7daafc98e94c66e4273e4c366949c76).

```diff
         underlying.approve(address(island), liq);
         if (range.lower == 0 && range.upper == 0) {
             uint256 mintShares = liq;
-            address shareTo = mintToSelf ? address(this) : recipient;
-            // @> VULN: island shares are minted to the user; redeem burns this contract, which has none
-            island.mint(mintShares, shareTo);
+            // Island shares are minted to this contract; redeem burns address(this).
+            island.mint(mintShares, address(this));
         } else {
             island.mint(liq, address(this));
         }
```

**Why it stops the exploit.** `run()` mints 1000 underlying on range `(0, 0)`. Those shares are credited to the Burve, so the caller's island balance is 0. The exploit then hits `require(userShares == N, "shares went to the user")` and reverts. The mint rolls back: the island holds 0 underlying, and the caller still has the 2000 seed. An honest mint of 1000 on that range, including with `mintToSelf` set to false, followed by `redeem(1000)` pays the 1000 underlying back.

**Provenance.** Pashov H-03 recommended `island.mint(mintShares, address(this))`. Commit e89ebff makes that change inside `mintIsland`, then deposits the shares with the station proxy for the recipient. This reduction has no station proxy, and `redeem` already burns `address(this)`, so the patch keeps only the recipient change. The reduction's `mintToSelf` flag no longer selects the recipient; the constructor argument stays so the existing `Exploit` still deploys both Burves.

**Verified with Foundry.** The patched copy is [patch/src/test/55214-h-03-incorrect-recipient-results-in-the-inability-to-properl.sol](patch/src/test/55214-h-03-incorrect-recipient-results-in-the-inability-to-properl.sol). [test/55214-h-03-incorrect-recipient-results-in-the-inability-to-properl_patch.sol](test/55214-h-03-incorrect-recipient-results-in-the-inability-to-properl_patch.sol) runs the same `Exploit` against it.

```bash
cd 55214-h-03-incorrect-recipient-results-in-the-inability-to-properl_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_wrong_recipient_blocks_redeem` (control, original code) | PASS: 1000 underlying stuck in the island, control redeem pays 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `shares went to the user`; island holds 0, the 2000 seed stays with the caller |
| `test_patched_islandRedeemReturnsUnderlying` (mint and redeem) | PASS: island-range redeem pays 1000, a non-zero range pays 1000, and `mintToSelf == true` pays 1000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on `island.mint(mintShares, address(this))`.

## How to reproduce

```bash
cd 55214-h-03-incorrect-recipient-results-in-the-inability-to-properl_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55214-h-03-incorrect-recipient-results-in-the-inability-to-properl.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Burve-security-review_2025-01-29.md
