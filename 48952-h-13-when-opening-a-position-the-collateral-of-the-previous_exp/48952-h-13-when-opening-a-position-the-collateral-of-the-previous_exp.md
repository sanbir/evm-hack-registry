# Rubicon — Opening a position reuses prior collateral for borrowing

> **Vulnerability classes:** liquidation-logic · direct-drain · account-ownership

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/48952-h-13-when-opening-a-position-the-collateral-of-the-previous_exp.sol](test/48952-h-13-when-opening-a-position-the-collateral-of-the-previous_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/48952-h-13-when-opening-a-position-the-collateral-of-the-previous.md -->
<!-- date: 2023-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Second openPosition consumes residual borrow room and can hit liquidation threshold |
| **Protocol** | [Rubicon](https://rubicon.finance) |
| **Bug class** | liquidation-logic · direct-drain · account-ownership |
| **Finding** | Code4rena 2023-04-rubicon · #48952 · H-13 · reporter **cccz** |
| **Report** | [code4rena.com/reports/2023-04-rubicon](https://code4rena.com/reports/2023-04-rubicon) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/48952-h-13-when-opening-a-position-the-collateral-of-the-previous.md) |
| **Status** | Confirmed. Reproduced as a standalone local synthetic. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

openPosition borrow budget uses _maxBorrow which includes residual capacity from prior positions on the shared Position account.

---

## The vulnerable code

See synthetic `test/48952-h-13-when-opening-a-position-the-collateral-of-the-previous.sol` (`@> VULN` markers).

**Fix:** Do not use prior-position residual capacity when sizing a new open.

---

## Root cause

openPosition borrow budget uses _maxBorrow which includes residual capacity from prior positions on the shared Position account.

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

Second openPosition consumes residual borrow room and can hit liquidation threshold

---

## Taxonomy

- `genome: liquidation-logic · direct-drain · account-ownership`
- `severity/high` · `platform/code4rena`

---

## Fix

**Size each open's borrow from its own margin, not the account's spare room.** `openPosition`
caps the new borrow at `thisRoom` (`initMargin * CF`, the room of this open's margin alone)
instead of `bath.maxBorrow(address(this))`, which also counts the unused room left by earlier
positions on the shared Position account. One line changes; the storage layout and the interface
are as before.

```diff
         // Room from THIS margin alone
         uint256 thisRoom = wmul(initMargin, CF);
 
-        // @> VULN: use protocol maxBorrow which includes residual capacity from prior positions
-        uint256 maxB = bath.maxBorrow(address(this)); // @> VULN: prior residual included
+        // FIX: size the borrow from this open's own margin; prior positions' residual room stays unused
+        uint256 maxB = thisRoom; // FIX: was bath.maxBorrow(address(this)), which adds prior residual
         // FIX: cap borrow budget to thisRoom only (do not consume prior residual for a new open).
 
         uint256 toBorrow = desiredExtra < maxB ? desiredExtra : maxB;
```

**Why it stops the exploit.** The harm comes from the second open (1e18 at 1.8x, wanting 0.8e18 of
borrow) being allowed to spend the first position's 0.1e18 buffer: `maxBorrow` is 0.8e18 (0.7e18
from the new margin plus the 0.1e18 left over), so the vulnerable code borrows the full 0.8e18 and
the account ends at debt 1.4e18 on 2e18 of collateral, liquidity 0. With the fix the budget is
0.7e18, the open borrows 0.7e18, and the account ends at debt 1.3e18 with 0.1e18 of liquidity
left. The run's check that it reached the threshold (`require(liquidityAfterSecond == 0)`)
reverts with `at liquidation threshold` and the whole run is rolled back.

**Provenance.** The Code4rena recommendation for H-13: do not use collateral from previous
positions for borrowing when opening a position. Rubicon acknowledged the issue but disputed the
severity, calling it intended behavior
([issue #545](https://github.com/code-423n4/2023-04-rubicon-findings/issues/545)); no fix is
linked, and Rubicon's current `Position._borrowLimit`
([rubi-protocol-v2](https://github.com/RubiconDeFi/rubi-protocol-v2/blob/master/contracts/utilities/poolsUtility/Position.sol))
still adds `_maxBorrow(_bathToken)` to the loop's first borrow. In the real contract the fix is to
drop that `.add(_max)` term, so `_loopBorrowed = wmul(_assetAmount, _collateralFactor)` whether or
not collateral was already supplied. In this reduction the same change is the one-line switch from
`bath.maxBorrow(address(this))` to `thisRoom`, which the PoC file's own comment names as the fix.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/48952-h-13-when-opening-a-position-the-collateral-of-the-previous.sol](patch/src/test/48952-h-13-when-opening-a-position-the-collateral-of-the-previous.sol);
[test/48952-h-13-when-opening-a-position-the-collateral-of-the-previous_patch.sol](test/48952-h-13-when-opening-a-position-the-collateral-of-the-previous_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_priorCollateralReused` (control, original code) | PASS: second open borrows 0.8e18; debt 1.4e18 on 2e18 collateral, liquidity 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `at liquidation threshold`; replaying the two opens gives debt 1.3e18, liquidity 0.1e18 |
| `test_patched_openPositionBorrowsOwnRoomOnly` (functionality) | PASS: a 1.6x open still borrows 0.6e18; a 1.8x open on an account with an earlier position borrows 0.7e18, the same as on a fresh account, and leaves the earlier 0.1e18 buffer untouched |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed Position. "Go to the fix" stops on the second open's borrow budget,
now 0.7e18 instead of 0.8e18.

---

## Sources

- [AuditVault finding #48952](https://github.com/Auditware/AuditVault/blob/main/findings/48952-h-13-when-opening-a-position-the-collateral-of-the-previous.md)
- [Code4rena report 2023-04-rubicon](https://code4rena.com/reports/2023-04-rubicon)
- Repo@commit: [code-423n4/2023-04-rubicon](https://github.com/code-423n4/2023-04-rubicon) · contracts/utilities/poolsUtility/Position.sol ~L537-L550
