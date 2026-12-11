# ELFi: a -110 margin update leaves WETH at 0 instead of 30

> **Vulnerability classes:** vuln/logic/incorrect-order-of-operations · vuln/logic/liquidation-logic

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/34767-h-5-updatepositionfrombalancemargin-function-returns-0-if-am.md -->
<!-- date: 2024-05 -->

## Key info

| | |
|---|---|
| **Protocol** | ELFi |
| **Finding** | Sherlock 2024-05-elfi-protocol H-5, AuditVault 34767 |
| **Vulnerable code** | `PositionMarginProcess.updatePositionFromBalanceMargin` |
| **Harm** | WETH from-balance ends at 0 instead of 30. The account borrows that 30. The control leaves 30 and borrows 0 |
| **Chain** | local synthetic |

## TL;DR

When the cross-margin change is negative and larger than a position's from-balance, the code sets `initialMarginInUsdFromBalance` to 0 and then computes the consumed token amount from that storage. The amount is 0. SOL's 50 is not subtracted from the -110, so WETH receives the whole -110 and its 90 is wiped. Fair ordering consumes 50 from SOL first, leaves -60, and WETH keeps 30. The missing 30 is borrowed.

## The vulnerable code

```solidity
if (position.initialMarginInUsdFromBalance <= addBorrowMarginInUsd) {
    position.initialMarginInUsdFromBalance = 0;
    // @> VULN: change amount is read after the storage was set to 0
    lastChange = position.initialMarginInUsdFromBalance * position.initialMargin / position.initialMarginInUsd;
}
```

SOL: margin 100, from-balance USD 50. The update is -110. `addBorrow` is 110. 50 <= 110, so from-balance becomes 0 and `lastChange` is 0. Remaining stays -110.

WETH: margin 100, from-balance USD 90. `addBorrow` is still 110. 90 <= 110, so WETH is also set to 0. It should have been decreased by 60 and left at 30.

The control computes `consumed` before the store:

```solidity
uint256 consumed = position.initialMarginInUsdFromBalance * position.initialMargin / position.initialMarginInUsd;
position.initialMarginInUsdFromBalance = 0;
```

SOL consumes 50. Remaining is -60. WETH's from-balance becomes 30. `borrowShortfall` transfers nothing.

## Root cause

The amount consumed from this position is derived from the same storage slot the previous line just cleared.

## Preconditions

Two cross positions. SOL from-balance USD is 50. WETH from-balance USD is 90. Both notionals are 100. The settled change is -110. No price update and no time change. This is not the `updateAllPositionFromBalanceMargin` bug.

## Attack walkthrough

1. The book is funded with 30, the amount fair accounting would retain. See [output.txt](output.txt).
2. `update(-110)` runs the buggy branch on SOL. `lastChange` is 0.
3. WETH is wiped. `wethLeft` is 0.
4. `borrowShortfall` sends 30 to the account.
5. The control's `updateFair(-110)` leaves WETH at 30 and borrows 0.

## Diagrams

```mermaid
flowchart TD
    A["Cross update is -110"] --> B["SOL from-balance 50 is set to 0"]
    B --> C["Consumed amount is read as 0"]
    C --> D["Remaining stays -110"]
    D --> E["WETH from-balance 90 is wiped to 0"]
    E --> F["Fair result would be 30"]
    F --> G["Account borrows the missing 30"]
```

## Impact

WETH's from-balance is 0 rather than 30. The account's margin is 30 too low, and it borrows that 30. The control keeps the 30 inside the book.

## Remediation

Read `initialMarginInUsdFromBalance * initialMargin / initialMarginInUsd` into the consumed amount before assigning 0.

## Fix

**Read the consumed amount before zeroing the from-balance.** In the branch of `update` that
empties a position's from-balance, the consumed amount is now computed first and the storage is
set to 0 second. The two lines swap places; the storage layout, the interface and the other
branch are unchanged.

```diff
                 if (position.initialMarginInUsdFromBalance <= addBorrowMarginInUsd) {
-                    position.initialMarginInUsdFromBalance = 0;
-                    // @> VULN: change amount is read after the storage was set to 0
+                    // FIX: read the consumed amount before the storage is set to 0
                     lastChange = position.initialMarginInUsdFromBalance * position.initialMargin / position.initialMarginInUsd;
+                    position.initialMarginInUsdFromBalance = 0;
                 } else {
```

**Why it stops the exploit.** The harm comes from SOL consuming 0 of the -110 because its
from-balance is read after it was cleared. With the fix SOL consumes 50 * 100 / 100 = 50, so only
-60 reaches WETH. WETH's 60 is below its 90, the `else` branch subtracts it, and WETH keeps 30.
`borrowShortfall` finds no shortfall and lends 0. The run's own check that the change was read as
0 (`require(book.lastChange() == 0)`) then reverts with `zero change`, and nothing moves. Applied
directly to the same book, the -110 update leaves SOL at 0, WETH at 30, and the book keeps its 30.

**Provenance.** The Sherlock finding ([issue 36](https://github.com/sherlock-audit/2024-05-elfi-protocol-judging/issues/36))
recommends exactly this reorder. Sherlock records that ELFi fixed it in
`0xCedar/elfi-perp-contracts` PR #15 and that the Lead Senior Watson signed off on the fix, but
that repository is private, so the shipped diff could not be checked. The patch applies the
recommendation to the PoC's `Margin.update`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/34767-h-5-updatepositionfrombalancemargin-function-returns-0-if-am.sol](patch/src/test/34767-h-5-updatepositionfrombalancemargin-function-returns-0-if-am.sol);
[test/34767-h-5-updatepositionfrombalancemargin-function-returns-0-if-am_patch.sol](test/34767-h-5-updatepositionfrombalancemargin-function-returns-0-if-am_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_weth_margin_is_0_instead_of_30_and_30_is_borrowed` (control, original code) | PASS: last change 0, WETH left 0, 30 borrowed |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `zero change`; the account gets 0; the same -110 update leaves WETH at 30, last change 60, 0 borrowed, the book keeps 30 |
| `test_patched_updateMatchesFairAccounting` (functionality) | PASS: for -110, -30, -140 and -200 the patched `update` gives the same from-balances as `updateFair`; -30 takes SOL from 50 to 20 and leaves WETH at 90 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed book. "Go to the fix" stops on the line that now reads SOL's 50 before
the from-balance is cleared.

## How to reproduce

```bash
cd 34767-h-5-updatepositionfrombalancemargin-function-returns-0-if-am_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/34767-h-5-updatepositionfrombalancemargin-function-returns-0-if-am.md
- Sherlock issue: https://github.com/sherlock-audit/2024-05-elfi-protocol-judging/issues/36
- Function: https://github.com/sherlock-audit/2024-05-elfi-protocol/blob/8a1a01804a7de7f73a04d794bf6b8104528681ad/elfi-perp-contracts/contracts/process/PositionMarginProcess.sol#L274-L338
- Repo: sherlock-audit/2024-05-elfi-protocol@8a1a01804a7de7f73a04d794bf6b8104528681ad
- Synthetic: [test/34767-h-5-updatepositionfrombalancemargin-function-returns-0-if-am.sol](test/34767-h-5-updatepositionfrombalancemargin-function-returns-0-if-am.sol)
