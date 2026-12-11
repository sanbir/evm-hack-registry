# The pool price check compares the TWAP with itself

> **Vulnerability classes:** vuln/oracle/deviation-check · vuln/logic/price-overwrite

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65730-h-02-variable-overwrite-in-checkpoolandgetcenterprice-create.md -->
<!-- date: 2026-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Spot 100 against TWAP 200 is accepted. The stored deviation is 0. The spot-versus-TWAP gap is 100 |
| **Vulnerable contract** | `Checker.check` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2026-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | The return variable starts as the spot and is then overwritten with the TWAP, so the deviation is `|twap - twap|` |

```mermaid
flowchart TD
    A["Spot is 100 and TWAP is 200"] --> B["The center variable is overwritten with the TWAP"]
    B --> C["VULN instant price and TWAP are both 200"]
    C --> D["Deviation is 0 and the 100 gap is accepted"]
    B --> E["Control keeps the spot"]
    E --> F["The gap is 100"]
```

## TL;DR

`checkPoolAndGetCenterPrice` writes the spot into its return variable and later decodes the TWAP into that same variable. The instant price is then derived from the overwritten value, so it matches the TWAP. The deviation is 0 on every call, including a spot of 100 against a TWAP of 200.

The control keeps the spot and returns `|100 - 200| = 100`. The quoted check accepts the call because 0 is within the limit of 10.

## The vulnerable code

```solidity
uint256 center = spot;
center = twap;
uint256 instant = center;
deviation = instant > twap ? instant - twap : twap - instant; // @> VULN: instant was derived from the overwritten center
accepted = deviation <= 10;
```

## Impact

A price gap of 100 passes a check whose limit is 10. Liquidity operations that trust this check proceed at the unchecked spot.

## Fix

**Take the instant price from the spot, not from the TWAP-overwritten center.** In `Checker.check`
the instant side of the deviation now reads `spot`, which is never overwritten, instead of
`center`, which already holds the TWAP. `center` still ends at the TWAP. The storage layout and
the interface do not change. The second edited line only changes a comment.

```diff
         spotStored = center;
         center = twap;
         overwritten = center;
-        uint256 instant = center;
+        uint256 instant = spot; // FIX: the instant price comes from the spot, kept apart from the TWAP-overwritten center
         instantStored = instant;
         twapStored = twap;
-        deviation = instant > twap ? instant - twap : twap - instant; // @> VULN: instant was derived from the overwritten center, so this is |twap - twap|
+        deviation = instant > twap ? instant - twap : twap - instant; // now |spot - twap|: the instant side is the untouched spot
         lastDeviation = deviation;
         accepted = deviation <= 10;
```

**Why it stops the exploit.** The harm is a zero deviation for spot 100 against TWAP 200. With the
fix, `check(100 ether, 200 ether)` stores an instant price of 100 ether and returns a deviation of
100 ether, and `accepted` is false. The run's check that the deviation is 0 (`require(gap == 0)`)
reverts with `deviation is 0`, the whole run is rolled back, and the probe holds 0 MISSED-GAP.

**Provenance.** Olas shipped this fix for the finding in
[commit c8ca1d8](https://github.com/valory-xyz/autonolas-tokenomics/commit/c8ca1d80a459bea23a66efca7555b1922dd4523d).
`checkPoolAndGetCenterPrice` now decodes the TWAP into a separate `twapSqrtPriceX96`. It computes
`instantPrice` from the preserved `slot0` value and sets the return value to the TWAP only after
the deviation check. The audit's recommendation is the same idea: cache the spot before the
overwrite and compute `instantPrice` from the cached value. This model already keeps the spot in
the `spot` parameter, so the equivalent is one line, `instant = spot`. The finding also names a
second root cause, early returns that skip the TWAP check for stale or new pools. This PoC does
not model that path, so the patch does not cover it.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65730-h-02-variable-overwrite-in-checkpoolandgetcenterprice-create.sol](patch/src/test/65730-h-02-variable-overwrite-in-checkpoolandgetcenterprice-create.sol).
[test/65730-h-02-variable-overwrite-in-checkpoolandgetcenterprice-create_patch.sol](test/65730-h-02-variable-overwrite-in-checkpoolandgetcenterprice-create_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_deviation_is_zero` (control, original code) | PASS: deviation 0, gap accepted, 100e18 MISSED-GAP marked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `deviation is 0`. Nothing is marked. `check(100e18, 200e18)` returns 100e18 and is not accepted |
| `test_patched_deviationMatchesSpotGap` (functionality) | PASS: gaps 0, 5 and 10 are accepted and 11 is rejected. Results match `CheckerFixed` above and below the TWAP |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed checker. "Go to the fix" stops where the instant price is stored: it is
the 100 spot, not the 200 TWAP.

## How to reproduce

```bash
cd 65730-h-02-variable-overwrite-in-checkpoolandgetcenterprice-create_exp
forge test -vv
```

`test_exploit_deviation_is_zero` asserts the deviation is 0 and the gap is accepted. `test_control_reports_the_spot_gap` asserts the gap is 100.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/65730-h-02-variable-overwrite-in-checkpoolandgetcenterprice-create.md
- Code4rena report: 2026-01-olas
