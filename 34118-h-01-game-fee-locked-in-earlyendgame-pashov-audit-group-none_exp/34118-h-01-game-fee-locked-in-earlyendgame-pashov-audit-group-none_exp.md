# Curio — earlyEndGame locks the 0.1 ETH game fee

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/34118-h-01-game-fee-locked-in-earlyendgame-pashov-audit-group-none.md -->
<!-- date: 2024-01 -->

## Key info

| | |
|---|---|
| **Protocol** | Curio |
| **Finding** | Pashov Audit Group Curio H-01, AuditVault 34118 |
| **Vulnerable code** | `Game.earlyEndGame` |
| **Harm** | 0.1 ETH of a 1 ETH pot stays in the game. The treasury receives 0 |
| **Chain** | local synthetic |

## TL;DR

`earlyEndGame` computes a 10 percent fee on a 1 ETH payout, subtracts 0.1 ETH from the player, and sends the player 0.9 ETH. It never forwards the fee. The game balance is 0.1 ETH and the treasury balance is 0. There is no other withdrawal of that balance. The fixed function sends the 0.1 ETH to the treasury and the game balance ends at 0.

## The vulnerable code

```solidity
uint256 gameFee = (playerPayout.payout * takeRate) / 100;
playerPayout.payout -= gameFee; // @> VULN: gameFee is taken from the player and left in this contract
feeTaken = gameFee;
(bool sent,) = player.call{value: playerPayout.payout}("");
```

The recommended fix is `treasury.call{value: gameFee}` after the deduction. That call is absent here.

## Root cause

The fee is an accounting decrease of the player's payout, not a transfer. The ETH that used to back the full payout remains in the contract with no path to the treasury.

## Preconditions

The admin calls `earlyEndGame` the way the game ends a match. The pot is 1 ETH and `takeRate` is 10. The player can receive ETH. The treasury is a separate address.

## Attack walkthrough

1. The game is funded with 1 ETH.
2. `earlyEndGame` sets the fee to 0.1 ETH and the payout to 0.9 ETH.
3. The player receives 0.9 ETH.
4. The game still holds 0.1 ETH. The treasury holds 0.

The control uses the same numbers and then pays the treasury. The game balance is 0 and the treasury holds 0.1 ETH.

## Diagrams

```mermaid
flowchart TD
    A["Game holds a 1 ETH pot"] --> B["Take rate is 10 percent"]
    B --> C["Fee of 0.1 ETH is subtracted from the payout"]
    C --> D["Player receives 0.9 ETH"]
    D --> E["0.1 ETH remains in the game"]
    E --> F["Treasury balance stays 0"]
```

## Impact

The treasury is owed 0.1 ETH and cannot collect it. The player was paid the net amount, so the missing fee is not the player's loss. It is locked in the game contract. A 10 percent fee on every early end accumulates the same way.

## Remediation

After the deduction, send `gameFee` to the treasury and revert if the call fails.

## Fix

**Send the deducted game fee to the treasury in earlyEndGame.** After the player is paid the net
payout, `earlyEndGame` sends `gameFee` to `treasury` and reverts with `treasury` if that call fails.
The deduction itself is unchanged (its comment is reworded); the storage layout and the interface
are as before.

```diff
         uint256 gameFee = (playerPayout.payout * takeRate) / 100;
-        playerPayout.payout -= gameFee; // @> VULN: gameFee is taken from the player and left in this contract
+        playerPayout.payout -= gameFee; // gameFee is forwarded to the treasury below
         feeTaken = gameFee;
         paidToPlayer = playerPayout.payout;
         (bool sent,) = player.call{value: playerPayout.payout}("");
         require(sent, "player");
+        (bool tsent,) = treasury.call{value: gameFee}(""); // FIX: deposit the game fee to the treasury
+        require(tsent, "treasury");
     }
```

**Why it stops the exploit.** The harm is the 0.1 ETH fee of a 1 ETH pot staying in the game while
the treasury gets nothing. With the fix the player still receives 0.9 ETH and the treasury receives
the 0.1 ETH fee, so the game balance after the early end is 0. The run's check that 0.1 ETH is stuck
(`require(stuck == 0.1 ether)`) reverts with `stuck` and the run is rolled back. Replaying the same
early end as the game's admin leaves the game with 0 and the treasury with 0.1 ETH. If the treasury
cannot accept ETH, the whole early end reverts instead of keeping the fee.

**Provenance.** Pashov Audit Group's recommendation for H-01
([report](https://github.com/pashov/audits/blob/master/team/md/Curio-security-review.md)): add
`treasury.call{value: gameFee}` at the end of `earlyEndGame` and revert if it fails. The report
lists a fixes-review commit of `curio-research/flagship-contracts`, but that repository is not
public, so the shipped code could not be checked. The patch uses the PoC's `require` string
(`"treasury"`, as in the file's own `earlyEndGameFixed`) instead of the recommendation's custom
error `ValueTransferFailed`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/34118-h-01-game-fee-locked-in-earlyendgame-pashov-audit-group-none.sol](patch/src/test/34118-h-01-game-fee-locked-in-earlyendgame-pashov-audit-group-none.sol);
[test/34118-h-01-game-fee-locked-in-earlyendgame-pashov-audit-group-none_patch.sol](test/34118-h-01-game-fee-locked-in-earlyendgame-pashov-audit-group-none_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attack` (control, original code) | PASS: player paid 0.9 ETH, 0.1 ETH stuck in the game, treasury 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `stuck`; the same early end leaves the game with 0 and the treasury with 0.1 ETH |
| `test_patched_earlyEndPaysPlayerAndTreasury` (functionality) | PASS: pots of 1 and 3 ETH pay the player 3.6 ETH and the treasury 0.4 ETH in total, the game ends with 0; non-admin calls revert |
| `test_patched_failedFeeTransferReverts` (functionality) | PASS: a treasury that rejects ETH makes `earlyEndGame` revert with `treasury`; the 1 ETH pot stays and the player is not paid |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed game. "Go to the fix" stops on the new transfer of the fee to the treasury.

## How to reproduce

```bash
cd 34118-h-01-game-fee-locked-in-earlyendgame-pashov-audit-group-none_exp
forge test -vv
```

## Sources

- AuditVault finding 34118
- https://github.com/pashov/audits/blob/master/team/md/Curio-security-review.md
