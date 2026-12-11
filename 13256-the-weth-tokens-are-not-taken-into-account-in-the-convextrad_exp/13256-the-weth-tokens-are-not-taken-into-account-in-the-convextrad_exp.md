# ConvexTradeExecutor.totalFunds ignores the WETH balance

> **Vulnerability classes:** vuln/logic/omitted-balance · vuln/defi/valuation

> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/13256-the-weth-tokens-are-not-taken-into-account-in-the-convextrad.md -->
<!-- date: 2022-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | `totalFunds` returns 28e18. The executor holds 38e18. The missing 10e18 is WETH |
| **Vulnerable contract** | `ConvexTradeExecutor.totalFunds` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` with 3 ETH |
| **Chain / block / date** | Ethereum model · block 0 · 2022-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Position value adds native ETH and leaves out `WETH.balanceOf` |

## TL;DR

`totalFunds` returns `positionInWantToken`, whose sum is staked LP value in ETH, idle LP value in ETH, and `address(this).balance`. The executor is also paid and stored in WETH. That balance is not in the sum. With 20e18 staked, 5e18 idle LP, 3 ETH, and 10 WETH, `totalFunds` returns 28e18. The position is worth 38e18. The fixed function adds `WETH.balanceOf(this)` and returns 38e18.

## Background

ConsenSys Diligence reviewed Brahma Fi in May 2022. Every trade executor's `totalFunds` is supposed to report every asset the contract holds, because later accounting uses that figure. `ConvexTradeExecutor.totalFunds` delegates to `ConvexPositionHandler.positionInWantToken`. `_getTotalBalancesInETH` values staked and idle Curve LP in ETH and then sets `ethBalance = address(this).balance`. WETH is a token balance, so it is invisible. The contract receives WETH up front and holds WETH again before a withdrawal.

## The vulnerable code

```solidity
ethOut = address(this).balance;
uint256 amount = stakedOut + lpOut + ethOut; // @> VULN: ETH is included. WETH is not.
```

The audited return is `stakedLpBalanceInETH + lpTokenBalanceInETH + ethBalance` in `ConvexPositionHandler.positionInWantToken`, and `ethBalance = address(this).balance` in `_getTotalBalancesInETH`.

## Root cause

Native ETH and WETH are the same asset in the position and different balances in the contract. The sum reads only the native balance. Ten WETH on the contract does not change `totalFunds`.

## Preconditions

- Staked LP has already been valued at 20e18 ETH.
- Idle LP has already been valued at 5e18 ETH.
- The executor holds 3 ETH and 10 WETH.
- Buggy total is 28e18. Fair total is 38e18.

## Attack walkthrough

1. `run` forwards 3 ETH into the executor. The 10 WETH is already there.
2. `totalFunds` stores the staked leg, the idle LP leg, and the 3 ETH, then adds those three.
3. The return value is 28e18. `WETH.balanceOf` is still 10e18.
4. The 10e18 gap is minted to the sink. The control adds the WETH balance and returns 38e18.

## Diagrams

```mermaid
flowchart TD
    Legs["Staked 20e18 plus idle LP 5e18 plus 3 ETH"] --> Sum["totalFunds adds those three legs"]
    Sum --> Report["Reported value is 28e18"]
    WethBal["Contract also holds 10 WETH"] --> Report
    Report --> Fair["Fair value is 38e18"]
    Fair --> Gap["10e18 of WETH is omitted"]
```

## Impact

Any accounting that trusts `totalFunds` understates the Convex leg by the full WETH balance. Here that is 10e18 out of a 38e18 position. Share price, withdrawal value, and the split between the no-loss leg and the rest of the vault are short by that WETH. The tokens are still in the contract. They are just not in the number.

## Remediation

Add the WETH balance to the ETH-denominated sum:

```diff
- uint256 amount = stakedLpBalanceInETH + lpTokenBalanceInETH + address(this).balance;
+ uint256 amount = stakedLpBalanceInETH + lpTokenBalanceInETH
+     + address(this).balance + WETH.balanceOf(address(this));
```

## Fix

**Add the executor's WETH balance to totalFunds.** The sum in `totalFunds` gains one term,
`weth.balanceOf(address(this))`. That is the only change: the storage layout, the interface and
the other legs (`stakedOut`, `lpOut`, `ethOut`) are as before.

```diff
     function totalFunds() external returns (uint256, uint256) {
         _getTotalBalancesInETH();
-        uint256 amount = stakedOut + lpOut + ethOut; // @> VULN: ETH is included. WETH is not.
+        uint256 amount = stakedOut + lpOut + ethOut + weth.balanceOf(address(this)); // FIX: WETH is counted too
         reported = amount;
         s3 = s2 + reported;
         return (amount, block.number);
```

**Why it stops the exploit.** The harm is the short total: 20e18 staked LP + 5e18 idle LP + 3 ETH
reported as 28e18 while 10 WETH sits in the executor. With the fix `totalFunds` returns 38e18. The
run's check that it got the short 28e18 (`require(got == BUGGY)`) reverts with `got`, the whole
run is rolled back, the sink holds 0 OMIT and the executor keeps its 10 WETH. Re-running the same
state after the revert, `totalFunds` returns 38e18.

**Provenance.** ConsenSys Diligence's recommendation (finding 5.3): include the WETH balance in
`totalFunds`. The report records no fix commit for this finding. Brahma's later Convex executors
take the same approach: `ConvexPositionHandler._getTotalBalancesInWantToken` in
[Brahma-fi/protected_moonshots](https://github.com/Brahma-fi/protected_moonshots/blob/master/contracts/ConvexExecutor/Frax/ConvexPositionHandler.sol)
adds `wantToken.balanceOf(address(this))` to the LP legs. The patch adds the term at the sum,
where the quoted code returns the total.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/13256-the-weth-tokens-are-not-taken-into-account-in-the-convextrad.sol](patch/src/test/13256-the-weth-tokens-are-not-taken-into-account-in-the-convextrad.sol);
[test/13256-the-weth-tokens-are-not-taken-into-account-in-the-convextrad_patch.sol](test/13256-the-weth-tokens-are-not-taken-into-account-in-the-convextrad_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_total_funds_omits_weth` (control, original code) | PASS: reported 28e18, fair 38e18, 10e18 OMIT marked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `got`; 0 OMIT marked, executor keeps 10 WETH; `totalFunds` returns 38e18 |
| `test_patched_totalFundsCountsEveryLeg` (functionality) | PASS: 28e18 with no WETH, 38e18 with 10 WETH, same total whether the 10 is held as ETH or WETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed executor. "Go to the fix" stops on the sum that now adds the WETH balance.

## How to reproduce

```bash
cd 13256-the-weth-tokens-are-not-taken-into-account-in-the-convextrad_exp
forge test -vv
```

## Sources

- AuditVault finding: [13256-the-weth-tokens-are-not-taken-into-account-in-the-convextrad](https://github.com/Auditware/AuditVault/blob/main/findings/13256-the-weth-tokens-are-not-taken-into-account-in-the-convextrad.md)
- ConsenSys Diligence, Brahma Fi, May 2022: https://consensys.net/diligence/audits/2022/05/brahma-fi/
