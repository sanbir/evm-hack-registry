# LEND H-20: multiple cross-chain borrows reuse the same collateral (Nx overborrow)

> **Vulnerability classes:** cross-chain · missing-collateral-lock · TOCTOU · overborrow
>
> **Reproduction:** a faithful minimal reproduction of the `borrowCrossChain`
> read-collateral-then-dispatch sequence (Sherlock `2025-05-lend-audit-contest`,
> `CrossChainRouter.sol` L113 @ `713372a1`) — the vulnerable "read collateral → send,
> no lock" ordering is preserved (marked `@>`). The destination market and collateral
> bookkeeping are faithful minimal doubles. Local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58389-h-20-multiple-cross-chain-borrows-using-same-collateral-sher.md -->
<!-- date: 2025-05 -->

## Root cause

`CrossChainRouter.borrowCrossChain` reads the borrower's **current** collateral and
ships it to the destination chain so the destination market can approve the borrow —
but it **never locks or reserves** that collateral on the source chain before
dispatching:

```solidity
// Get current collateral amount for the LayerZero message
(, uint256 collateral) =
    lendStorage.getHypotheticalAccountLiquidityCollateral(msg.sender, LToken(_lToken), 0, 0);

_send(_destEid, _amount, 0, collateral, msg.sender, destLToken, address(0), _borrowToken, ...); // @> no lock
```

The collateral is only registered as used after the destination confirms
(`_handleValidBorrowRequest`). In the window before confirmation, the borrower can
fire multiple `borrowCrossChain` requests to **different destination chains**, each
carrying the **full** collateral value. Each destination approves the full borrow
independently — so N destinations lend N× the collateral.

## Attack walkthrough

```mermaid
flowchart TD
  A["Attacker posts 1,000 collateral on Chain A"] --> B["borrowCrossChain(1,000 → Chain B)"]
  A --> C["borrowCrossChain(1,000 → Chain C)"]
  B --> D["Chain B reads collateral = 1,000 (unlocked) → approves 1,000"]
  C --> E["Chain C reads collateral = 1,000 (still unlocked) → approves 1,000"]
  D --> F["2,000 borrowed against 1,000 collateral"]
  E --> F
  F --> G["1,000 is unbacked debt → protocol loss"]
```

## Impact

- **N× overborrow against a single collateral position.** With two destination
  chains, the attacker borrows 2,000 against 1,000 of collateral; 1,000 is unbacked
  debt the protocol eats. The factor scales with the number of destination chains.
- No special privileges; any borrower can do it by dispatching concurrent requests
  before any confirmation locks the collateral.

## PoC

Registry (Foundry, local deploy — exploit path + a collateral-locking control):

```bash
cd 58389-h-20-multiple-cross-chain-borrows-using-same-collateral-sh_exp
forge test -vv
```

Expected: `test_attacker_doubleBorrowsSameCollateral` PASS (2,000 borrowed vs 1,000
collateral, 1,000 unbacked) and `test_control_fixedLocksCollateral` PASS (locking the
collateral before dispatch makes the second borrow revert, capping the total at
1,000). The browser EVM Playground is served at
`/hacks/58389-h-20-multiple-cross-chain-borrows-using-same-collateral-sh/`.

## Remediation

Reserve (lock) the collateral on the source chain **before** dispatching the borrow
request, and release it if the destination rejects. A concurrent second request then
sees reduced availability and cannot reuse the same collateral.

## Fix

**Lock the borrowed amount on the source chain before dispatching the borrow.**
`borrowCrossChain` now refuses an amount the free collateral cannot cover and reserves it
with `store.lock(msg.sender, _amount)` (the `LendStorage` reservation the PoC already has)
before it sends the request. Nothing else changes: no new state, same interface, the
destination market and `LendStorage` are untouched.

```diff
         // Get current collateral amount for the LayerZero message
         uint256 collateral = store.availableCollateral(msg.sender);
 
-        // @> The collateral is shipped to the destination and the borrow is
-        // @> approved there, but it is NEVER locked/reserved on the source chain
-        // @> before sending — so the next request re-reads the SAME full value.
+        // FIX: reserve the borrowed amount on the source chain BEFORE sending, so a
+        // concurrent request to another destination only sees what is left.
+        require(_amount <= collateral, "insufficient collateral");
+        store.lock(msg.sender, _amount);
         dest.handleBorrow(msg.sender, _amount, collateral);
```

**Why it stops the exploit.** The attack needs the second request (to destination C) to
read the same 1,000 of free collateral as the first. With the fix, the first request locks
its 1,000 before destination B lends, so the second one reads `1,000 - 1,000 = 0` and
reverts with `insufficient collateral`. The revert rolls back the whole run: destination C
keeps its 1,000 and no unbacked debt reaches the sink (profit 0 instead of 1,000). Borrows
that together stay within the collateral still go through.

**Provenance.** The fix follows the finding's mitigation (Sherlock issue
[#851](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/851)):
lock the collateral in `lendStorage` before sending the request and refuse requests the
free collateral cannot cover. The issue is labelled Sponsor Confirmed / Will Fix and links
a fix commit in `tenfinance/Lend-V2` (`2061b75`), but that repository is not public, so the
shipped code could not be read. The PoC has no destination-confirmation step, so the patch
has no lock release; in Lend-V2 the pending lock would be cleared when the confirmed borrow
is registered (`_handleValidBorrowRequest`) and released if the destination rejects.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58389-h-20-multiple-cross-chain-borrows-using-same-collateral-sh.sol](patch/src/test/58389-h-20-multiple-cross-chain-borrows-using-same-collateral-sh.sol);
[test/58389-h-20-multiple-cross-chain-borrows-using-same-collateral-sh_patch.sol](test/58389-h-20-multiple-cross-chain-borrows-using-same-collateral-sh_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attacker_doubleBorrowsSameCollateral` (control, original code) | PASS: 2,000 borrowed against 1,000 of collateral, 1,000 unbacked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `insufficient collateral`; step by step, the first borrow locks 1,000, the second reverts, 1,000 borrowed in total, destination C keeps 1,000, sink 0 |
| `test_patched_splitBorrowsUpToCollateral` (functionality) | PASS: 600 + 400 borrowed on two destinations against 1,000 of collateral; one more unit is refused |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed router. "Go to the fix" stops on the check that rejects the
second borrow.

## References

- Sherlock 2025-05-lend-audit-contest, issue #851: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/851
- Vulnerable code: https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/713372a1ccd8090ead836ca6b1acf92e97de4679/Lend-V2/src/LayerZero/CrossChainRouter.sol#L113
