# Rubicon — Last borrowed asset is not collateralized

> **Vulnerability classes:** liquidation-logic · direct-drain · liquidation-underwater

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/48954-h-15-the-last-borrowed-asset-will-not-be-collateralized-and_exp.sol](test/48954-h-15-the-last-borrowed-asset-will-not-be-collateralized-and_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/48954-h-15-the-last-borrowed-asset-will-not-be-collateralized-and.md -->
<!-- date: 2023-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Final swapped asset sits free on Position; debt equals full CF of supplied margin only |
| **Protocol** | [Rubicon](https://rubicon.finance) |
| **Bug class** | liquidation-logic · direct-drain · liquidation-underwater |
| **Finding** | Code4rena 2023-04-rubicon · #48954 · H-15 · reporter **cccz** |
| **Report** | [code4rena.com/reports/2023-04-rubicon](https://code4rena.com/reports/2023-04-rubicon) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/48954-h-15-the-last-borrowed-asset-will-not-be-collateralized-and.md) |
| **Status** | Confirmed. Reproduced as a standalone local synthetic. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

_borrowLoop supplies, borrows, swaps but never supplies the last swapped asset as collateral.

---

## The vulnerable code

See synthetic `test/48954-h-15-the-last-borrowed-asset-will-not-be-collateralized-and.sol` (`@> VULN` markers).

**Fix:** After the loop, supply remaining asset balance as collateral.

---

## Root cause

_borrowLoop supplies, borrows, swaps but never supplies the last swapped asset as collateral.

---

## Preconditions

Protocol deployed with the vulnerable code paths from the Code4rena contest.

---

## Attack walkthrough

See PoC `run()` and [output.txt](output.txt).

---

## Diagrams

```mermaid
sequenceDiagram
    participant User
    participant Protocol
    User->>Protocol: trigger vulnerable path
    Protocol->>Protocol: hit @> VULN line
    Protocol-->>User: harm realized
```

---

## Impact

Final swapped asset sits free on Position; debt equals full CF of supplied margin only

---

## Taxonomy

- `genome: liquidation-logic · direct-drain · liquidation-underwater`
- `severity/high` · `platform/code4rena`

---

## Fix

**Supply the asset left after the borrow loop as collateral.** After `_borrowLoop` returns,
`openPosition()` supplies the asset balance still on `Position` (the asset bought with the last
borrow) to the lending market and adds it to `supplied`. The storage layout and the external
interface are unchanged; `_borrowLoop` itself is untouched.

```diff
         // one loop at 100% of max borrow (toBorrow = WAD)
         uint256 got = _borrowLoop(initMargin, WAD);
 
-        // @> VULN: loop ends without supplying the swapped asset as collateral
-        freeAsset = asset.balanceOf(address(this)); // @> VULN: last borrowed/swapped asset left free
-        // FIX: supplied += _supply(asset, balanceOf(this));
-        require(freeAsset == got, "free should equal last swap");
-        // Intentionally NOT calling bath.supplyAsset(freeAsset).
+        // FIX: after the loop, supply the asset left on Position as collateral
+        uint256 rest = asset.balanceOf(address(this)); // the last swapped asset (== got)
+        asset.approve(address(bath), rest);
+        bath.supplyAsset(rest); // FIX: the last swapped asset becomes collateral too
+        supplied += rest; // freeAsset stays 0: nothing is left uncollateralized
     }
```

**Why it stops the exploit.** The harm is the 0.7e18 asset the loop buys with borrowed quote and
then leaves outside the collateral: the market sees 1e18 of collateral against 0.7e18 of debt, the
full CF, so liquidity is 0 and any price drop liquidates. With the fix that 0.7e18 is supplied too:
collateral is 1.7e18, debt is still 0.7e18, and the position opens with 1.7 × 0.7 − 0.7 = 0.49e18
of headroom. The PoC's `run()` asserts the bug (`free == 7e17`), so on the patched code it reverts
with `0.7e18 free asset expected`.

**Provenance.** This is the recommendation of the Code4rena finding
([issue #423](https://github.com/code-423n4/2023-04-rubicon-findings/issues/423)): when the loop in
`openPosition` ends, `_supply` the asset balance left in the contract and add it to
`currentBathTokenAmount`. Rubicon confirmed the issue, but the thread links no fix and the public
[rubi-protocol-v2](https://github.com/RubiconDeFi/rubi-protocol-v2) repository has no change to
`Position.sol` after the audited code, so the patch applies the recommendation to this PoC's reduced
`Position` (`supplied` stands in for `currentBathTokenAmount`). The model's in-contract check
`require(freeAsset == got)`, which only asserted the bug, goes away with the vulnerable lines.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/48954-h-15-the-last-borrowed-asset-will-not-be-collateralized-and.sol](patch/src/test/48954-h-15-the-last-borrowed-asset-will-not-be-collateralized-and.sol);
[test/48954-h-15-the-last-borrowed-asset-will-not-be-collateralized-and_patch.sol](test/48954-h-15-the-last-borrowed-asset-will-not-be-collateralized-and_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_lastAssetUncollateralized` (control, original code) | PASS: 0.7e18 asset left free, collateral 1e18, debt 0.7e18, liquidity 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `0.7e18 free asset expected`; the same calls leave no free asset, collateral 1.7e18, debt 0.7e18, liquidity 0.49e18 |
| `test_patched_openPositionCollateralizesAllAsset` (honest user, 5e18 margin) | PASS: collateral 8.5e18, debt 3.5e18, nothing left on `Position`, liquidity 2.45e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `Position`. "Go to the fix" stops on the `supplyAsset` call that
turns the last swapped asset into collateral.

---

## Sources

- [AuditVault finding #48954](https://github.com/Auditware/AuditVault/blob/main/findings/48954-h-15-the-last-borrowed-asset-will-not-be-collateralized-and.md)
- [Code4rena report 2023-04-rubicon](https://code4rena.com/reports/2023-04-rubicon)
- Repo@commit: [code-423n4/2023-04-rubicon](https://github.com/code-423n4/2023-04-rubicon) · contracts/utilities/poolsUtility/Position.sol _borrowLoop ~L251-L269
