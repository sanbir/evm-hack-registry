# Coinflip — a winning bet leaves 90 tokens locked in Flip

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/fee-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55483-c-02-bet-amount-remains-locked-in-the-flip-contract-when-pla.md -->
<!-- date: 2025-02 -->

## Key info

| | |
|---|---|
| **Protocol** | Coinflip |
| **Finding** | Pashov Audit Group, AuditVault 55483 |
| **Vulnerable code** | win settlement in `Flip` |
| **Harm** | A 100 bet at a 10% fee locks 90 in Flip. Staking pays 190 and receives 10, a loss of 180. Returning the whole bet locks 0 and the loss is 90. |
| **Chain** | local synthetic |

## TL;DR

On a win, Flip forwards `stakingFee = fee - managerFee` and leaves the rest of the bet where it sits. The report's numbers are a 100 bet, a 10% fee, and a 0 manager share, so 10 moves and 90 stays. Staking still pays the 190 net payout. Its balance falls by 180. The recommended transfer is `betAmount - managerFee`, which returns 100 and leaves Flip empty. Staking then falls by 90, the fair payout.

## The vulnerable code

```solidity
uint256 managerFee = (fee * 0) / BPS;
// @> VULN: only the fee is forwarded; the rest of the bet stays here
uint256 stakingFee = fee - managerFee;
if (stakingFee > 0) {
    token.transfer(address(staking), stakingFee);
}
```

The report replaces `stakingFee` with `stakingAmount = game.betAmount - managerFee` and always transfers that amount.

## Root cause

The amount returned to staking is the fee, not the bet minus the manager's cut. The winning payout is still the full net payout, so the unreturned bet cannot back later games.

## Preconditions

The player bets 100. Fee is 10% and the manager win fee is 0. The published path is a win on one coin. This reproduction settles that win directly. The randomness callback is not the bug. Staking starts with 1000 so it can pay 190. Any player can take the path.

## Attack walkthrough

1. Bet 100. Flip holds 100.
2. Settle the win. Net payout is 190. Staking sends 190 to the player.
3. `stakingFee` is 10. Flip sends 10 and keeps 90.
4. Staking's balance is 820.
5. The fixed Flip sends `100 - 0 = 100` and ends at 0.
6. That staking pool ends at 910. The gap versus 820 is the locked 90.

## Diagrams

```mermaid
flowchart TD
    A["Player bets 100 and wins"] --> B["Staking pays net payout of 190"]
    B --> C["VULN: Flip forwards only the 10 fee"]
    C --> D["90 stays locked in Flip"]
    D --> E["Staking is down 180"]
    E --> F["Forwarding the whole bet locks 0 and the loss is 90"]
```

## Impact

Every settled win freezes `bet - fee` inside Flip. On these parameters that is 90 of the 100, and the staking pool that pays winners is 90 shorter than the payout alone requires. The fixed forward leaves nothing stuck and the pool is short only the 90 of player profit.

## Remediation

Transfer `betAmount - managerFee` to staking, not `fee - managerFee`.

## Fix

**Forward the winning bet minus the manager share to staking.** On the vulnerable branch of `resolveWin`, Flip now computes `stakingAmount = betAmount - managerFee` and transfers that amount to staking. Storage layout and the `resolveWin` signature stay the same. The existing `fixedForward` control branch is left as written.

```diff
         } else {
-            // @> VULN: only the fee is forwarded; the rest of the bet stays here
-            uint256 stakingFee = fee - managerFee;
+            // FIX: forward the bet minus the manager share; the rest of the bet returns to staking
+            uint256 stakingAmount = betAmount - managerFee;
             if (managerFee > 0) {
                 require(token.transfer(manager, managerFee), "manager");
             }
-            if (stakingFee > 0) {
-                require(token.transfer(address(staking), stakingFee), "fee");
+            if (stakingAmount > 0) {
+                require(token.transfer(address(staking), stakingAmount), "full bet");
             }
             locked = token.balanceOf(address(this));
         }
```

**Why it stops the exploit.** `run()` bets 100 and settles a win. Staking still pays 190. `managerFee` is 0, so `stakingAmount` is 100. Flip forwards 100 and `locked` is 0. `run()` requires `locked == 90 ether` and reverts with `locked`. The revert rolls the transfers back: Flip holds 0, staking holds 1000, the player still holds 200, and the recorded profit is 0.

**Provenance.** This is the change Pashov C-02 recommends ([Coinflip security review, 2025-02-05](https://github.com/pashov/audits/blob/master/team/md/Coinflip-security-review_2025-02-05.md)): replace `stakingFee = fee - managerFee` with `stakingAmount = game.betAmount - managerFee` and transfer that amount to staking. The report names a fixes-review commit `a3b2f1e75eed8c76aa3c4e03211540eb9b2aca99`, but `play-turbo/coinflip-contracts` is not publicly reachable, so the shipped tree could not be checked. The patch applies the recommendation on this reduction's vulnerable branch. The original settlement paid the manager and staking before `transferPayout`; this reduction pays the player first and then returns the bet. That order is unchanged.

**Verified with Foundry.** The patched copy is [patch/src/test/55483-c-02-bet-amount-remains-locked-in-the-flip-contract-when-pla.sol](patch/src/test/55483-c-02-bet-amount-remains-locked-in-the-flip-contract-when-pla.sol). [test/55483-c-02-bet-amount-remains-locked-in-the-flip-contract-when-pla_patch.sol](test/55483-c-02-bet-amount-remains-locked-in-the-flip-contract-when-pla_patch.sol) runs the same `Exploit` against it. The original [test/55483-c-02-bet-amount-remains-locked-in-the-flip-contract-when-pla_exp.sol](test/55483-c-02-bet-amount-remains-locked-in-the-flip-contract-when-pla_exp.sol) is the control.

```bash
cd 55483-c-02-bet-amount-remains-locked-in-the-flip-contract-when-pla_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_harm_and_control` (control, original code) | PASS: `run()` completes; Flip keeps 90 of the 100 bet and staking ends at 820 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `locked`; Flip stays 0, staking stays 1000, the player still holds 200 |
| `test_patched_winForwardsFullBet` (functionality) | PASS: an honest win pays the player 190, returns 100 to staking, leaves Flip at 0, and staking ends at 910 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the transfer of `stakingAmount`, where Flip sends the whole 100 bet to staking.

## How to reproduce

```bash
cd 55483-c-02-bet-amount-remains-locked-in-the-flip-contract-when-pla_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55483-c-02-bet-amount-remains-locked-in-the-flip-contract-when-pla.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Coinflip-security-review_2025-02-05.md
- Reviewed tree: https://github.com/play-turbo/coinflip-contracts/tree/e8bc317e5cb0a7b27c91d23fc47c83b4524bfa8e
