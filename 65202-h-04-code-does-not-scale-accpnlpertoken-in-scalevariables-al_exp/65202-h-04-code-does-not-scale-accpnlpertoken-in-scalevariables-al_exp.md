# Ostium `scaleVariables` settles PnL at 20 instead of 10

> **Vulnerability classes:** vuln/arithmetic/decimal-mismatch · vuln/logic/price-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65202-h-04-code-does-not-scale-accpnlpertoken-in-scalevariables-al.md -->
<!-- date: 2025-09 -->

## Key info

| | |
|---|---|
| **Protocol** | Ostium |
| **Finding** | Pashov H-04, AuditVault 65202 |
| **Vulnerable code** | `Vault.scaleVariables` |
| **Harm** | Settlement pays 20 tokens; the fair PnL is 10; off by 10 |
| **Chain** | local synthetic |

## TL;DR

`scaleVariables` scales `accPnlPerToken` only when it is negative. A vault with 100 tokens, 100 shares and trader profit of 10 has `accPnlPerToken` of 0.1. A 90-token deposit mints 100 shares and leaves the accumulator at 0.1. Implied PnL becomes `200 * 0.1 = 20` instead of 10. Settlement pays the trader 20. Scaling the positive accumulator pays 10.

## The vulnerable code

```solidity
uint256 supply = totalSupply();
// @> VULN: a positive accPnlPerToken is left unchanged, so implied PnL grows with the new shares
if (accPnlPerToken < 0) {
    accPnlPerToken = accPnlPerToken * supply.toInt256()
        / (isDeposit ? (supply + shares).toInt256() : (supply - shares).toInt256());
}
```

The control applies that same ratio when the accumulator is positive: `0.1e18 * 100 / 200 = 0.05e18`, and `0.05 * 200 = 10`.

## Root cause

The sign check treats a positive per-token PnL as "already correct". It is correct only for the old supply. New shares inherit the old per-token value, so the implied total doubles when the share supply doubles.

## Preconditions

`accPnlPerToken` is positive. A deposit increases the share supply. The numbers are the report's example, scaled by 1e18: 100 tokens, 100 shares, profit 10, deposit 90.

## Attack walkthrough

1. The depositor adds 90 tokens and receives 100 shares.
2. `scaleVariables` sees a positive accumulator and writes nothing.
3. Supply is 200 and `accPnlPerToken` is still 0.1e18.
4. `settle` pays `20e18` to the trader.
5. The fair payment is `10e18`. The difference is `10e18`.

## Diagrams

```mermaid
flowchart TD
    A["100 tokens, 100 shares, PnL 10"] --> B["Deposit 90 and mint 100 shares"]
    B --> C["VULN: positive accPnlPerToken is not scaled"]
    C --> D["Implied PnL becomes 20"]
    D --> E["Trader is paid 20"]
    E --> F["Fair settlement is 10, off by 10"]
```

## Impact

Traders are settled 20 tokens of PnL when the open profit is 10. The extra 10 comes out of depositor equity. The control pays 10.

## Remediation

Scale `accPnlPerToken` by `supply / (supply + shares)` on deposits, and by `supply / (supply - shares)` on withdrawals, for both signs.

## Fix

**Scale accPnlPerToken on every deposit and withdrawal, whatever its sign.** The sign check in
`scaleVariables` changes from `accPnlPerToken < 0` to `accPnlPerToken != 0`, so a positive
accumulator is rescaled by `supply / (supply + shares)` on deposits and `supply / (supply - shares)`
on withdrawals, exactly as a negative one already was. The formula, the storage layout and the
interface are unchanged.

```diff
     function scaleVariables(uint256 shares, bool isDeposit) public {
         uint256 supply = totalSupply();
-        // @> VULN: a positive accPnlPerToken is left unchanged, so implied PnL grows with the new shares
-        if (accPnlPerToken < 0) {
+        // FIX: scale the accumulator whatever its sign, so implied PnL (acc * supply) is unchanged
+        if (accPnlPerToken != 0) {
             accPnlPerToken = accPnlPerToken * supply.toInt256()
                 / (isDeposit ? (supply + shares).toInt256() : (supply - shares).toInt256());
         }
```

**Why it stops the exploit.** The 90-token deposit still buys 100 shares (equity 100 - 10 = 90),
but `scaleVariables` now rescales the positive accumulator: `0.1e18 * 100 / 200 = 0.05e18`. With
200 shares the implied PnL is `0.05 * 200 = 10`, the traders' real profit. The run's check that the
accumulator stayed at 0.1e18 reverts with `acc not scaled`, the whole run is rolled back and the
trader is paid nothing. An honest deposit followed by `settle()` on the patched vault pays 10, not 20.

**Provenance.** Pashov Audit Group's recommendation for H-04: always scale `accPnlPerToken` in
`scaleVariables()`. Ostium acknowledged the finding and shipped no fix: in
[0xOstium/smart-contracts-public](https://github.com/0xOstium/smart-contracts-public/blob/8390ce4/src/OstiumVault.sol)
at v1.5.0, `scaleVariables` still rescales only when `effectiveAccPnlPerTokenUsed() < 0`. The patch
uses `!= 0` rather than dropping the check: a zero accumulator scales to zero either way.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65202-h-04-code-does-not-scale-accpnlpertoken-in-scalevariables-al.sol](patch/src/test/65202-h-04-code-does-not-scale-accpnlpertoken-in-scalevariables-al.sol);
[test/65202-h-04-code-does-not-scale-accpnlpertoken-in-scalevariables-al_patch.sol](test/65202-h-04-code-does-not-scale-accpnlpertoken-in-scalevariables-al_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_settlement_off_by_10` (control, original code) | PASS: 100 shares minted, `accPnlPerToken` left at 0.1e18, trader paid 20e18 (fair 10e18) |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `acc not scaled`; trader paid 0, vault keeps 100e18, supply 100e18 |
| `test_patched_depositKeepsImpliedPnl` (functionality) | PASS: 90 tokens buy 100 shares, `accPnlPerToken` 0.05e18, `settle()` pays 10e18, depositors keep 180e18 |
| `test_patched_scaleVariablesBothSignsAndDirections` (functionality) | PASS: positive withdrawal of 50 of 100 shares takes 0.1e18 to 0.2e18; negative deposit takes -0.1e18 to -0.05e18 as before; zero stays zero |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops on the sign check that now lets the
positive accumulator be scaled.

## How to reproduce

```bash
cd 65202-h-04-code-does-not-scale-accpnlpertoken-in-scalevariables-al_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/65202-h-04-code-does-not-scale-accpnlpertoken-in-scalevariables-al.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Ostium-security-review_2025-09-14.md
