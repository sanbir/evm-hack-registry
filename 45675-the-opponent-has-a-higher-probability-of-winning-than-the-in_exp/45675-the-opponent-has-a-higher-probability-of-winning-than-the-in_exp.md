# Xyro: an exact-price tie pays both stakes to the opponent

> **Vulnerability classes:** `vuln/logic/wrong-condition` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45675-the-opponent-has-a-higher-probability-of-winning-than-the-in.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Initiator's 10 ETH stake paid to the opponent. Opponent ends with 20 ETH |
| **Vulnerable contract** | `OneVsOneExactPrice.finalize` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `diff1 < diff2` pays the initiator. Every other case, including a tie, pays the opponent |

## TL;DR

Settlement pays the initiator only when their guess is strictly closer. If both guesses are the same distance from the price, the else branch pays the opponent the combined stake. Price mark 100, initiator 90, opponent 110. Both distances are 10. The opponent receives 20 ETH and the initiator receives 0. A tie refunds 10 ETH to each player.

## Background

Zokyo's 29 August 2024 Xyro review of `OneVsOneExactPrice`. Players cannot submit the same price, but they can still land equally far from the settlement price, one above and one below.

## The vulnerable code

```solidity
if (diff1 < diff2) {
    treasury.distribute(g.depositAmount * 2, g.initiator, g.depositAmount, g.fee);
} else {
    // @> VULN: a tie (diff1 == diff2) pays the opponent instead of refunding both stakes
    treasury.distribute(g.depositAmount * 2, g.opponent, g.depositAmount, g.fee);
}
```

`finalPrice / 1e14` is 100. `diff1` is `100 - 90`. `diff2` is `110 - 100`. The comparison is false, so the opponent is paid `depositAmount * 2`.

## Root cause

Equality is not a third outcome. The else branch treats a tie as an opponent win.

## Preconditions

- Each player escrows 10 ETH. The initiator's price is 90 and the opponent's is 110.
- Settlement price divides by `1e14` to 100. Fee is 0.
- `finalize` is callable once both stakes are in the treasury. It is not an owner-only action.

## Attack walkthrough

1. Both players approve and `createGame` pulls 10 ETH from each into the treasury.
2. `finalize` computes both distances as 10.
3. The else branch sends 20 ETH to the opponent.
4. The initiator balance is 0. The treasury is empty.
5. The control refunds 10 ETH to each address when the distances are equal.

## Diagrams

```mermaid
flowchart TD
    A["Initiator guesses 90 and opponent guesses 110"] --> B["Each escrows 10 ETH"]
    B --> C["Settlement mark is 100 so both distances are 10"]
    C --> D["VULN else branch pays the opponent"]
    D --> E["Opponent holds 20 ETH and initiator holds 0"]
    C --> F["Control refunds 10 ETH to each player"]
```

## Impact

The initiator loses the 10 ETH stake on a tie that should have been a push. The opponent is paid as if they were strictly closer. Every equal-distance game mis-pays the same way.

## Remediation

If `diff1 == diff2`, refund each deposit and finish the game. Pay the opponent only when `diff2 < diff1`.

## Fix

**Refund both stakes when the two guesses are equally close.** The `else` in `finalize` becomes
`else if (diff1 > diff2)`, so the opponent is paid only when strictly closer, and a new final arm
handles `diff1 == diff2` by returning each player's own stake. Nothing else changes: the storage
layout, the interface and the strictly-closer payouts are as before. This is the fix Xyro shipped
([xyro-io/smart-contracts commit 3c194f8](https://github.com/xyro-io/smart-contracts/commit/3c194f8164c1842dcf65f30dc1ac3e36cf46f3cf),
"OneVsOneExactPrice: equal price diff game cancel").

```diff
         if (diff1 < diff2) {
             treasury.distribute(g.depositAmount * 2, g.initiator, g.depositAmount, g.fee);
-        } else {
-            // @> VULN: a tie (diff1 == diff2) pays the opponent instead of refunding both stakes
+        } else if (diff1 > diff2) {
+            // FIX: the opponent is paid only when strictly closer
             treasury.distribute(g.depositAmount * 2, g.opponent, g.depositAmount, g.fee);
+        } else {
+            // FIX: a tie (diff1 == diff2) refunds each player's stake
+            treasury.distribute(g.depositAmount, g.initiator, g.depositAmount, 0);
+            treasury.distribute(g.depositAmount, g.opponent, g.depositAmount, 0);
         }
```

**Why it stops the exploit.** The attack relies on the tie falling into the opponent's branch.
With price mark 100 and guesses 90 and 110, `diff1` and `diff2` are both 10, so neither strict
comparison holds and the tie arm runs. The initiator gets 10 ETH back and the opponent gets 10 ETH
back. The run's check that the opponent holds 20 ETH (`require(opponentBalance == 20 ether)`)
reverts with `opponent takes both stakes`, and the whole run is rolled back: each player keeps
its 10 ETH and the treasury holds 0. The same tie settled on the patched game outside the run
leaves 10 ETH with each player.

**Provenance.** Zokyo recommended a refund to both players when `diff1 == diff2`. Xyro's commit
3c194f8 does exactly that: `else if (diff1 > diff2)` for the opponent's win and a final `else`
that calls `ITreasury.refund(depositAmount, initiator)` and `ITreasury.refund(depositAmount, opponent)`
and emits `ExactPriceCancelled`. This PoC's model `Treasury` has no `refund` function, so the tie
arm calls `distribute(depositAmount, player, depositAmount, 0)`, which in the model transfers the
stake back with no fee, the same effect as Xyro's refund. The event is left out because the model
contract emits no events.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45675-the-opponent-has-a-higher-probability-of-winning-than-the-in.sol](patch/src/test/45675-the-opponent-has-a-higher-probability-of-winning-than-the-in.sol);
[test/45675-the-opponent-has-a-higher-probability-of-winning-than-the-in_patch.sol](test/45675-the-opponent-has-a-higher-probability-of-winning-than-the-in_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_tie_pays_the_opponent` (control, original code) | PASS: opponent holds 20 ETH, initiator 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `opponent takes both stakes`; each player keeps 10 ETH, treasury 0; the same tie settled outside the run refunds 10 ETH to each |
| `test_patched_strictlyCloserPlayerStillWins` (functionality) | PASS: initiator 95 vs opponent 110 at mark 100 pays the initiator 20 ETH; 90 vs 105 pays the opponent 20 ETH |
| `test_patched_tieRefundsBothPlayers` (functionality) | PASS: 300 vs 200 at mark 250 refunds 10 ETH to each, treasury 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the tie arm that refunds the
initiator's 10 ETH stake.

## How to reproduce

```bash
cd 45675-the-opponent-has-a-higher-probability-of-winning-than-the-in_exp
forge test -vv
```

`test_exploit_tie_pays_the_opponent` asserts the opponent holds 20 ETH and the initiator holds 0. `test_control_tie_refunds_both_players` asserts each holds 10 ETH. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45675-the-opponent-has-a-higher-probability-of-winning-than-the-in.md
- Zokyo report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-08-29-Xyro.md
