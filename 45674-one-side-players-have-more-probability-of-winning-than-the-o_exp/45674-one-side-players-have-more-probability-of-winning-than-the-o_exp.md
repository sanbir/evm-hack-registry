# Xyro UpDown: an unchanged price pays the down side both stakes, 100 USDC

> **Vulnerability classes:** `vuln/logic/wrong-condition`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45674-one-side-players-have-more-probability-of-winning-than-the-o.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 50 USDC. The up bettor's stake is paid to the down bettor on a tie. The down bettor receives 100 |
| **Vulnerable contract** | `UpDown.finalizeGame` |
| **Attacker EOA** | `0x000000000000000000000000000000000000b26a` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Equal price fails a strict greater-than check and is settled as a down win |

## TL;DR

Up bettors win only when `uint192(finalPrice / 1e14)` is strictly greater than `startingPrice`. If the price is unchanged, the comparison fails and the else branch pays the down side. Each side deposited 50 USDC at 1,000e18. Finalization pays the down bettor 100 USDC and the up bettor 0. The control adds an equal-price branch and refunds 50 to each side.

## Background

Zokyo's 29 August 2024 review of Xyro. Players bet that an asset price will be up or down versus the price when the round opened. The report says the down side also wins when the price is equal, so betting down is the better side by probability. The recommended third case refunds both sides when the price does not move.

## The vulnerable code

```solidity
uint256 finalPrice = oracle.price();
Game storage _game = _stored;
// @> VULN: a tie fails the strict greater-than check, so down betters take the whole pot
if (uint192(finalPrice / 1e14) > _game.startingPrice) {
    uint256 finalRate = treasury.calculateUpDownRate(_game.totalDepositsDown, _game.totalDepositsUp, fee);
    // pay upPlayers
} else {
    uint256 finalRate = treasury.calculateUpDownRate(_game.totalDepositsUp, _game.totalDepositsDown, fee);
    // pay downPlayers
}
```

`startingPrice` was stored as `uint192(openPrice / 1e14)`. An unchanged oracle price produces the same scaled integer, and `>` is false.

## Root cause

There are two branches and three outcomes. Equal is grouped with down. With a zero fee, `calculateUpDownRate(50, 50, 0)` is 2e18, so the down deposit of 50 is paid as 100.

## Preconditions

- One up player and one down player have each deposited 50 USDC. The treasury holds 100.
- The open price and the close price are both 1,000e18.
- The fee is 0.
- Anyone may call `finalizeGame` once the round is ready. This run calls it in the same transaction as the assertion.

## Attack walkthrough

1. The scaled close price is `1000e18 / 1e14`. The stored start price is the same integer.
2. The equality check in the exploit confirms the tie before finalization.
3. `finalizeGame` reads the oracle again and takes the else branch.
4. The treasury transfers 100 USDC to the down bettor.
5. The up bettor's balance stays 0. The down bettor holds the whole pot.
6. The control refunds 50 USDC to each player when the scaled prices are equal.

## Diagrams

```mermaid
flowchart TD
    A["Open and close are both 1000e18"] --> B["Scaled prices are equal"]
    B --> C["VULN: strict greater-than fails"]
    C --> D["Else branch treats the tie as a down win"]
    D --> E["Treasury pays 100 USDC to the down bettor"]
    E --> F["Up bettor receives 0"]
    B --> G["Control refunds a tie"]
    G --> H["Each side receives its 50 USDC back"]
```

## Impact

The up bettor loses 50 USDC on a round the price did not move. The down bettor receives 100 USDC, which is their own stake plus the up stake. Every tied round is a down win, so the down side has the higher probability the report describes. The control returns 50 to each side.

## Remediation

Add a third branch for `scaled == startingPrice` that refunds each player their deposit, which is the recommendation in the Zokyo report. Keep the strict greater-than branch for an up win and the less-than branch for a down win.

## Fix

**Settle an unchanged price as a refund, not a down win.** `finalizeGame` keeps the strict
greater-than check for an up win, pays the down side only when the scaled price is strictly
lower, and adds a third branch for an equal price that refunds every up and down player their
own deposit. The storage layout and the interface are unchanged. This is the fix Xyro shipped
([commit f742532, "UpDown: equal price case"](https://github.com/xyro-io/smart-contracts/commit/f742532c305a5ab96b07101a53812deebb577db5)).

```diff
             emit UpDownFinalized(finalPrice, true, currentGameId);
-        } else {
+        } else if (uint192(finalPrice / 1e14) < _game.startingPrice) { // FIX: down wins only on a strictly lower price
             uint256 finalRate = treasury.calculateUpDownRate(_game.totalDepositsUp, _game.totalDepositsDown, fee);
             for (uint256 i = 0; i < downPlayers.length; i++) {
                 treasury.distributeWithoutFee(finalRate, downPlayers[i], depositAmounts[downPlayers[i]]);
             }
             emit UpDownFinalized(finalPrice, false, currentGameId);
+        } else if (uint192(finalPrice / 1e14) == _game.startingPrice) { // FIX: an unchanged price refunds both sides
+            for (uint256 i = 0; i < upPlayers.length; i++) {
+                treasury.refund(upPlayers[i], depositAmounts[upPlayers[i]]);
+            }
+            for (uint256 i = 0; i < downPlayers.length; i++) {
+                treasury.refund(downPlayers[i], depositAmounts[downPlayers[i]]);
+            }
         }
     }
```

**Why it stops the exploit.** The harm is the tie being paid as a down win. With the fix, a
scaled close price equal to `startingPrice` fails both the `>` and the `<` checks and takes the
refund branch: the up bettor gets its 50 USDC back and the down bettor gets 50, not 100. The run's
check that the up bettor ended with 0 (`require(upGot == 0)`) reverts with `up paid`, so the whole
run is rolled back and the treasury keeps the 100 USDC pot. Finalizing the same tied round
directly refunds 50 USDC to each side and empties the treasury.

**Provenance.** Zokyo recommended a third case that refunds users when the price is unchanged, and
marks the finding Resolved. Xyro's commit f742532 is that change: the `else` becomes
`else if (< startingPrice)` and a new `else if (== startingPrice)` refunds each player through the
treasury. The patch applies those two branches with the model's `treasury.refund(user, amount)`.
The protocol's branch also deletes the player arrays, resets the round data and emits
`UpDownCancelled` (and a follow-up commit, cea2194, clears `isParticipating`); the model's win
branches reset no round state and have no cancel event, so that bookkeeping is left out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45674-one-side-players-have-more-probability-of-winning-than-the-o.sol](patch/src/test/45674-one-side-players-have-more-probability-of-winning-than-the-o.sol);
[test/45674-one-side-players-have-more-probability-of-winning-than-the-o_patch.sol](test/45674-one-side-players-have-more-probability-of-winning-than-the-o_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_tie_pays_down_the_whole_pot` (control, original code) | PASS: tie, down bettor receives 100 USDC, up bettor 0 |
| `test_patched_exploitBlocked` (same round, patched code) | PASS: `run()` reverts with `up paid`; treasury keeps 100 USDC; finalizing the tie refunds 50 to each side |
| `test_patched_upWinsOnHigherPrice` (functionality) | PASS: close at 1,001e18, up bettor receives 100, down 0 |
| `test_patched_downWinsOnLowerPrice` (functionality) | PASS: close at 999e18, down bettor receives 100, up 0 |
| `test_patched_subScaleMoveRefunds` (functionality) | PASS: a move below the 1e14 scale is a tie, 50 back to each side |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same round against the fixed game. "Go to the fix" stops on the equal-price branch that refunds
both sides.

## How to reproduce

```bash
cd 45674-one-side-players-have-more-probability-of-winning-than-the-o_exp
forge test -vv
```

`test_exploit_tie_pays_down_the_whole_pot` asserts the scaled prices match, the down bettor receives 100 USDC, and the up bettor receives 0. `test_control_tie_refunds_both_sides` asserts each side is refunded 50. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45674-one-side-players-have-more-probability-of-winning-than-the-o.md
- Zokyo report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-08-29-Xyro.md
