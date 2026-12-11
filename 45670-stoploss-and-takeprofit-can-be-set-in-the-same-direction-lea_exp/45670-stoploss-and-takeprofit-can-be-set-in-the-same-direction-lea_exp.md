# A long whose stop sits above the start pays the stop-loss voters

> **Vulnerability classes:** `vuln/logic/wrong-condition`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45670-stoploss-and-takeprofit-can-be-set-in-the-same-direction-lea.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 ether staked on take-profit |
| **Vulnerable contract** | `SetupGame.createSetup` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Stop and target checked with OR |

## TL;DR

The report's example is a long with start 10, take-profit 20, and stop 15. `createSetup` accepts it because the require uses `||`. The round ends at 25. The stop at 15 is hit before the target at 20, the stop side is paid the 200 ether pot, and the take-profit stake is gone. `SetupGameFixed` uses `&&` and reverts on those prices, while start 10, stop 5, target 20 is accepted.

## Background

Zokyo's 29 August 2024 Xyro review. `Setup.createSetup` requires `startingPrice / 1e14 > stopLossPrice || startingPrice / 1e14 < takeProfitPrice` for a long. The report says stop-loss voters are then always the winners.

## The vulnerable code

```solidity
bool accepted = stopBelow || targetAbove; // @> VULN: OR accepts a long whose stop is above the start
// FIX: accepted = stopBelow && targetAbove
require(accepted, "Wrong tp or sl price");
```

The change that removes the harm:

```diff
- bool accepted = stopBelow || targetAbove;
+ bool accepted = stopBelow && targetAbove;
```

## Root cause

One true side is enough to pass the require. The target being above the start hides a stop that is also above the start. Settlement walks the price from 10 to 25 and treats the first level, 15, as the stop.

## Preconditions

- `startingPrice` is `10 * 1e14`, so the compared price is 10.
- Take-profit stakes 100 ether and stop-loss stakes 100 ether.
- The end price is 25.

## Attack walkthrough

1. `createSetup(true, 20, 15)` is accepted.
2. Both sides stake 100 ether.
3. `resolve(25)` sets `slWon`.
4. The game transfers 200 ether to the attacker.
5. The fixed contract reverts on the same prices and accepts stop 5 with target 20.

## Diagrams

```mermaid
flowchart TD
    A["Long created with stop 15 and target 20"] --> B["VULN OR accepts the setup"]
    B --> C["Price ends at 25 and crosses 15 first"]
    C --> D["Stop voters receive the 200 ether pot"]
    B --> E["Control AND reverts on the same prices"]
```

## Impact

The take-profit staker loses 100 ether. The attacker who voted stop receives the 200 ether pot, including their own stake and the take-profit stake.

## Remediation

Require both sides of the check with `&&`, which is the fix in the Zokyo report.

## Fix

**Require both the stop and the target on the correct side of the start.** `createSetup` joins
the two price checks with `&&` instead of `||`, in the long branch and in the short branch. A long
now needs its stop below the start and its target above it; a short needs its stop above and its
target below. Nothing else changes: same storage layout, same interface, same revert message.

```diff
         if (isLong_) {
             bool stopBelow = uint192(startingPrice) / 1e14 > stopLossPrice;
             bool targetAbove = uint192(startingPrice) / 1e14 < takeProfitPrice;
-            bool accepted = stopBelow || targetAbove; // @> VULN: OR accepts a long whose stop is above the start
+            bool accepted = stopBelow && targetAbove; // FIX: AND, the stop must be below the start and the target above it
             // FIX: accepted = stopBelow && targetAbove
             require(accepted, "Wrong tp or sl price");
         } else {
             bool stopAbove = uint192(startingPrice) / 1e14 < stopLossPrice;
             bool targetBelow = uint192(startingPrice) / 1e14 > takeProfitPrice;
-            require(stopAbove || targetBelow, "Wrong tp or sl price");
+            require(stopAbove && targetBelow, "Wrong tp or sl price"); // FIX: same AND for a short
         }
```

**Why it stops the exploit.** The attack needs the game to accept a long with stop 15 and target
20 at start 10, so that a rise to 25 crosses the stop first. With the fix, `stopBelow` (10 > 15)
is false, so `accepted` is false whatever the target is, and `createSetup` reverts with
`Wrong tp or sl price`. The revert unwinds `run()`: no setup is stored, nothing is staked, the
attacker receives 0 instead of the 200 ether pot, and the exploit keeps its 200 ether of tokens.

**Provenance.** Zokyo's recommendation: use `&&` instead of `||`. The report marks the finding
Resolved but links no fix commit, and Xyro's contracts are not public, so the shipped code could
not be checked. The report says the short branch has the same bug, so the patch applies the same
change there.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45670-stoploss-and-takeprofit-can-be-set-in-the-same-direction-lea.sol](patch/src/test/45670-stoploss-and-takeprofit-can-be-set-in-the-same-direction-lea.sol);
[test/45670-stoploss-and-takeprofit-can-be-set-in-the-same-direction-lea_patch.sol](test/45670-stoploss-and-takeprofit-can-be-set-in-the-same-direction-lea_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_stop_takes_pot` (control, original code) | PASS: stop side wins, the attacker receives the 200 ether pot, the take-profit staker is left with 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Wrong tp or sl price`; no setup, no pot paid, the attacker holds 0 and the exploit keeps its 200 ether |
| `test_patched_validLongStillWorks` (functionality) | PASS: long with stop 5 and target 20 is accepted; resolving at 25 pays the take-profit voter the 200 ether pot |
| `test_patched_shortChecksBothSides` (functionality) | PASS: short with target 12 and stop 15 is rejected; target 5 and stop 15 is accepted |
| `test_patched_longTargetBelowStartRejected` | PASS: long with target 8 and stop 5 is rejected |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed game. "Go to the fix" stops on the `&&` that is now false for
stop 15, just before the require reverts.

## How to reproduce

```bash
cd 45670-stoploss-and-takeprofit-can-be-set-in-the-same-direction-lea_exp
forge test -vv
```

`test_exploit` is the harm. The control test is the guarded path. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45670-stoploss-and-takeprofit-can-be-set-in-the-same-direction-lea.md
- Zokyo report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-08-29-Xyro.md
