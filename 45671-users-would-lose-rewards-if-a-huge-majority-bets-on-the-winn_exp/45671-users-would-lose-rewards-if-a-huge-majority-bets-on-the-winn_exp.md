# Xyro: the UpDown payout rate rounds to zero

> **Vulnerability classes:** `vuln/arithmetic/precision-loss` · `vuln/logic/reward-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45671-users-would-lose-rewards-if-a-huge-majority-bets-on-the-winn.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Winning side deposited 100,000,000 and is paid 99,000,000. 1,000,100 tokens stay in the treasury |
| **Vulnerable contract** | `Treasury.calculateUpDownRate` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · local · 2024-08 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | Payout rate rounded to 0 when winners dominate |

## TL;DR

`calculateUpDownRate` divides the net losing pot, times `FEE_DENOMINATOR`, by the net winning pot. With 100 on the losing side and 100,000,000 on the winning side, that quotient is 0. `distributeWithoutFee` then pays the winner their deposit minus the 1 percent fee and none of the other side. 1,000,100 tokens remain in the treasury.

## Background

Zokyo's 29 August 2024 Xyro review. The report shows the rate used by the UpDown game, and notes the same shape in the setup-game rate. The fee used here is 100 and `FEE_DENOMINATOR` is 10,000, which is 1 percent. The huge side is the winner, which is the case the title describes and the case in which the published division rounds to 0.

## The vulnerable code

```solidity
lostTeamTotal *= 10 ** token.decimals();
wonTeamTotal *= 10 ** token.decimals();
uint256 lostTeamFee = (lostTeamTotal * updownFee) / FEE_DENOMINATOR;
uint256 wonTeamFee = (wonTeamTotal * updownFee) / FEE_DENOMINATOR;
rate = ((lostTeamTotal - lostTeamFee) * FEE_DENOMINATOR) / (wonTeamTotal - wonTeamFee); // @> VULN: rounds to 0
```

```solidity
uint256 wonAmount = (initialDeposit - withdrawnFees) + ((initialDeposit - withdrawnFees) * rate) / FEE_DENOMINATOR;
```

## Root cause

The numerator is the small losing pot. The denominator is the large winning pot. No extra precision is applied, so the integer quotient is 0 whenever the losers are a small fraction of the winners.

## Preconditions

- Fee is 1 percent.
- Losing deposits are 100 tokens and winning deposits are 100,000,000 tokens.
- One player holds the winning side and is paid with `distributeWithoutFee`.

## Attack walkthrough

1. The losing side deposits 100 tokens.
2. The winning side deposits 100,000,000 tokens.
3. Finalize calls `calculateUpDownRate(100, 100_000_000, 100)`.
4. Both totals are scaled by 1e18, fees are subtracted, and the division is 0.
5. The winner is paid 99,000,000 tokens.
6. The treasury keeps 1,000,100 tokens: the 1,000,000 winner fee plus the 100 losing pot.

## Diagrams

```mermaid
flowchart TD
    A["Losing side deposits 100"] --> B["Winning side deposits 100,000,000"]
    B --> C["Finalize scales both pots by 1e18"]
    C --> D["VULN net lost times 10,000 divided by net won is 0"]
    D --> E["Winner is paid 99,000,000"]
    E --> F["Treasury keeps 1,000,100"]
```

## Impact

The winning depositor receives 1,000,000 tokens less than they deposited, and none of the losing pot. The treasury balance after the payout is 1,000,100 ether units. A rate that keeps an extra 1e18 in the numerator is non-zero for the same inputs.

## Remediation

Scale the rate numerator by an extra fixed-point factor before dividing, and divide the payout by the same factor, so a small losing pot still produces a non-zero rate.

## Fix

**Compute the UpDown rate in 1e9 units instead of 1e4.** `calculateUpDownRate` multiplies the net
losing pot by a new constant `RATE_PRECISION_AMPLIFIER = 1e9` instead of `FEE_DENOMINATOR`
(10,000), and `distributeWithoutFee` divides the reward by the same constant. Fees are still
computed in `FEE_DENOMINATOR` units; the storage layout and the external interface are unchanged
(a constant takes no storage slot). This is the precision scale Xyro's deployed Treasury uses.

```diff
 contract Treasury {
     uint256 public constant FEE_DENOMINATOR = 10_000;
+    uint256 public constant RATE_PRECISION_AMPLIFIER = 1e9; // FIX: precision of the reward rate (Xyro Treasury)
     uint256 public fee = 100; // 1%
```

```diff
         collectedFee += lostTeamFee + wonTeamFee;
-        rate = ((lostTeamTotal - lostTeamFee) * FEE_DENOMINATOR) / (wonTeamTotal - wonTeamFee); // @> VULN: rounds to 0
-        // FIX: scale the numerator by an extra 1e18 before dividing, and divide the payout by that same 1e18
+        rate = ((lostTeamTotal - lostTeamFee) * RATE_PRECISION_AMPLIFIER) / (wonTeamTotal - wonTeamFee); // FIX: rate in 1e9 units, not 1e4
     }
 
     function distributeWithoutFee(uint256 rate, address to, uint256 initialDeposit) public {
         initialDeposit *= 10 ** token.decimals();
         uint256 withdrawnFees = (initialDeposit * fee) / FEE_DENOMINATOR;
-        uint256 wonAmount = (initialDeposit - withdrawnFees) + ((initialDeposit - withdrawnFees) * rate) / FEE_DENOMINATOR; // STORY6
+        uint256 wonAmount = (initialDeposit - withdrawnFees) + ((initialDeposit - withdrawnFees) * rate) / RATE_PRECISION_AMPLIFIER; // STORY6
```

**Why it stops the exploit.** The harm is the zero rate: 99e18 net lost times 10,000 is smaller
than 99,000,000e18 net won, so the winner got 99,000,000 back and none of the losing pot. With the
1e9 scale the rate is 1,000, and the winner is paid 99,000,000 + 99,000,000 × 1,000 / 1e9 =
99,000,099 tokens. The treasury keeps 1,000,001 tokens, exactly the fees it booked in
`collectedFee`, instead of 1,000,100. The PoC's `run()` asserts the zero rate
(`require(lastRate() == 0, "rate")`), so on the patched code it reverts with `rate` and is rolled
back. Rounding is not gone, but it moves to the ninth decimal of the rate: in a 1,000 vs 3,000 game
the winner is short 0.00000099 tokens.

**Provenance.** Zokyo's recommendation is only "ensure there is sufficient precision when
calculating the rate", and the report marks the finding Resolved without a fix link. Xyro's
deployed Treasury on Arbitrum
([implementation 0x58d8…532d](https://arbiscan.io/address/0x58d814419bbfae3be789a827db084bbf17d4532d#code),
the treasury of the verified UpDown 1.3.0 contract
[0xdfab…86ce](https://arbiscan.io/address/0xdfab44cacf80124761df97d688e93b7ad83f86ce#code))
declares `RATE_PRECISION_AMPLIFIER = 1000000000`, multiplies the rate numerator by it in
`calculateRate` and divides by it in `universalDistribute`. The patch takes only that precision
change. The rest of that later code (per-game `locked` balances, rakeback, the fee taken from the
losing side only) is a wider refactor that this bug does not need. The Remediation section above
suggests an extra 1e18 factor; the patch uses the 1e9 Xyro shipped, which already gives a non-zero
rate here.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45671-users-would-lose-rewards-if-a-huge-majority-bets-on-the-winn.sol](patch/src/test/45671-users-would-lose-rewards-if-a-huge-majority-bets-on-the-winn.sol);
[test/45671-users-would-lose-rewards-if-a-huge-majority-bets-on-the-winn_patch.sol](test/45671-users-would-lose-rewards-if-a-huge-majority-bets-on-the-winn_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_rate_zero_pays_winner_99_and_locks_the_pot` (control, original code) | PASS: rate 0, winner paid 99,000,000, treasury keeps 1,000,100 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `rate`; replaying the same deposits and finalize gives rate 1,000, winner paid 99,000,099, treasury keeps 1,000,001 = `collectedFee` |
| `test_patched_balancedGamesPayTheLosingPot` (functionality) | PASS: 1,000 vs 1,000 pays 1,980 and keeps the 20 in fees; 1,000 vs 3,000 has rate 333,333,333 and pays 3,959.99999901 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed Treasury. "Go to the fix" stops on the rate line, which now yields 1,000
instead of 0.

## How to reproduce

```bash
cd 45671-users-would-lose-rewards-if-a-huge-majority-bets-on-the-winn_exp
forge test -vv
```

`test_exploit_rate_zero_pays_winner_99_and_locks_the_pot` asserts rate 0, a 99,000,000 payout, and a 1,000,100 treasury balance. `test_control_extra_precision_rate_is_nonzero` asserts the scaled rate is above 0. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45671-users-would-lose-rewards-if-a-huge-majority-bets-on-the-winn.md
- Zokyo report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-08-29-Xyro.md
