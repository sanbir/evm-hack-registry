# FIVA AMM: the PT-to-SY balance check ignores locked SY and the user loses the PT

> **Vulnerability classes:** vuln/logic/state-update · vuln/input-validation/missing

> **Reproduction:** cheatcode-free local synthetic of the FunC check. The report's numbers are used: 1000 SY, 900 locked, 200 PT in, 0 SY out. Full trace: [output.txt](output.txt). PoC: [test/57088-an-incorrect-balance-check-for-the-pt-to-sy-swap-can-lead-to_exp.sol](test/57088-an-incorrect-balance-check-for-the-pt-to-sy-swap-can-lead-to_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57088-an-incorrect-balance-check-for-the-pt-to-sy-swap-can-lead-to.md -->
<!-- date: 2025-05 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/dex` · `severity/high` · Trail of Bits FIVA, May 2025. The original check is FunC; this is that comparison.

## Key info

| | |
|---|---|
| **Protocol** | FIVA yield tokenization |
| **Finding** | Trail of Bits, AuditVault 57088, high |
| **Vulnerable code** | `handle_swap_pt_for_sy` |
| **Harm** | User pays 200 PT and receives 0 SY. 900 of 1000 SY is locked. The check never looks at `syLocked` |
| **Chain** | local synthetic |

## TL;DR

Other swaps reject `sy_out > total_supply_sy - sy_locked - MINIMUM_LIQUIDITY`. The PT-to-SY swap drops `sy_locked`. With 1000 SY of which 900 is locked, a 200 PT swap is under the raw total, so it is accepted. The pool takes the 200 PT. It cannot pay 200 SY from the unlocked 100, so the user receives nothing. The fixed check includes `syLocked` and returns before `transferFrom`, and the user still has 200 PT.

On TON the SY payout is a later message, which is why a failed payout does not roll the PT pull back. This reproduction commits the pull and then skips the payout for the same reason: the unlocked balance is not the balance the check used.

## The vulnerable code

```solidity
// @> VULN: compares syOut to totalSupplySy and ignores syLocked
if (syOut < floorOut || syOut > (totalSupplySy - MINIMUM_LIQUIDITY)) {
    return 0;
}
pt.transferFrom(msg.sender, address(this), ptIn);
```

## Diagrams

```mermaid
flowchart TD
    A["Pool has 1000 SY and 900 is locked"] --> B["User swaps 200 PT"]
    B --> C["Check uses total SY and not syLocked"]
    C --> D["200 is under 999 so the check passes"]
    D --> E["Pool pulls 200 PT"]
    E --> F["Unlocked SY is only 100"]
    F --> G["User receives 0 SY and has 0 PT"]
```

## Fix

**Subtract the locked SY in the PT-to-SY swap's balance check.** `handle_swap_pt_for_sy` now
rejects `syOut > totalSupplySy - syLocked - MINIMUM_LIQUIDITY`, the bound the other swaps already
use. Only that comparison (and its comment) changes; storage layout and interface stay the same.
This is the fix FIVA shipped for TOB-FIVA-8 in PR #136, as recorded in Trail of Bits' fix review
([report](https://github.com/trailofbits/publications/blob/master/reviews/2025-05-FIVA-yieldtokenizationprotocol-securityreview.pdf)).

```diff
     function handle_swap_pt_for_sy(uint256 ptIn, uint256 minSyOut) external returns (uint256 syOut) {
         syOut = ptIn;
         uint256 floorOut = minSyOut > MIN_SWAP_AMOUNT ? minSyOut : MIN_SWAP_AMOUNT;
-        // @> VULN: compares syOut to totalSupplySy and ignores syLocked
-        if (syOut < floorOut || syOut > (totalSupplySy - MINIMUM_LIQUIDITY)) {
+        // FIX: compare syOut with the unlocked SY (totalSupplySy - syLocked), as the other swaps do
+        if (syOut < floorOut || syOut > (totalSupplySy - syLocked - MINIMUM_LIQUIDITY)) {
             return 0;
         }
         pt.transferFrom(msg.sender, address(this), ptIn);
```

**Why it stops the exploit.** The loss happens because the check lets 200 SY through against
1000 - 1 = 999, and the PT is pulled before the payout finds only 100 SY unlocked. With the fix
the bound is 1000 - 900 - 1 = 99 SY, so the 200 PT swap returns 0 before `pt.transferFrom`.
The pool takes 0 PT, the user keeps its 200 PT, and the pool's 1000 SY and its accounting are
unchanged.

**Provenance.** Trail of Bits' fix review marks the finding Resolved in FIVA PR #136
(`Fiva-protocol/contracts_v2`, not public): the `sy_out` check in `handle_swap_pt_for_sy` now
deducts the locked SY from the total SY supply. It is also the report's short-term
recommendation. The patch applies it to this PoC's Solidity model of the FunC check.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57088-an-incorrect-balance-check-for-the-pt-to-sy-swap-can-lead-to.sol](patch/src/test/57088-an-incorrect-balance-check-for-the-pt-to-sy-swap-can-lead-to.sol);
[test/57088-an-incorrect-balance-check-for-the-pt-to-sy-swap-can-lead-to_patch.sol](test/57088-an-incorrect-balance-check-for-the-pt-to-sy-swap-can-lead-to_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_takes_pt_and_pays_no_sy` (control, original code) | PASS: 200 PT moved into the pool, 0 SY received, user left with 0 PT |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: swap returns 0; pool takes 0 PT, user keeps 200 PT, pool still holds 1000 SY |
| `test_patched_swapWithinUnlockedSyStillWorks` (swap still works) | PASS: 100 SY rejected (99 payable), 50 then 49 SY swapped and paid in full |
| `test_patched_unlockedPoolSwapsAsBefore` (no locked SY) | PASS: 200 PT swapped for 200 SY, as before the fix |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same swap against the fixed AMM. "Go to the fix" stops on the balance check that now rejects the
swap before any PT moves.
