# g8keep: a failed migration stores the bonding-curve reserves backwards

> **Vulnerability classes:** `vuln/logic/state-update` · `vuln/logic/price-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45307-h-02-incorrect-reserve-assignment-leads-to-reserve-mismatch.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1 WETH buys dust G8; the fair quote is more than 80 G8 |
| **Vulnerable contract** | `BondingCurve._handleMigrationFailed` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Local synthetic · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | tokenAmount is written into reserve0, the ETH reserve |

## TL;DR

After a failed migration the curve holds 5 WETH and 500 G8. `_handleMigrationFailed` stores the token amount in `reserve0` and the ETH amount in `reserve1`. `buy` uses `reserve0` as the input reserve, so 1 WETH quotes dust instead of about 83 G8. The curve keeps the WETH.

## The vulnerable code

```solidity
function _handleMigrationFailed(uint256 ethAmount, uint112 tokenAmount) internal {
    curveStatus = curveStatus | 1;
    reserve0 = tokenAmount;
    reserve1 = uint112(ethAmount);
}
```

The assignment should be `reserve0 = uint112(ethAmount)` and `reserve1 = tokenAmount`.

## Root cause

The two reserve slots are filled in the opposite order from the one `buy` and `getAmountOut` assume.

## Preconditions

- The curve already holds 5 WETH and 500 G8.
- A failed migration is recorded with those amounts.

## Attack walkthrough

1. `handleMigrationFailed(5 WETH, 500 G8)` sets the failed-migration flag.
2. `reserve0` becomes 500 G8 and `reserve1` becomes 5 WETH.
3. The buyer pays 1 WETH.
4. The quote uses the swapped reserves. The output is less than a thousandth of the fair buy, and the curve's WETH balance is 6.

## Diagrams

```mermaid
flowchart TD
    A["Curve holds 5 WETH and 500 G8"] --> B["Failed migration writes reserves"]
    B --> C["reserve0 is 500 G8 and reserve1 is 5 WETH"]
    C --> D["buy quotes 1 WETH against those slots"]
    D --> E["Buyer receives dust and the curve keeps the WETH"]
```

## Impact

Buys and sells price the pool backwards. This run pays 1 WETH for dust G8 while the true reserves would return more than 80 G8.

## Fix

**Store the ETH amount in reserve0 and the token amount in reserve1 on a failed migration.**
`_handleMigrationFailed` swaps its two reserve assignments: `reserve0` (the ETH reserve that
`buy` quotes against) gets `uint112(ethAmount)` and `reserve1` gets `tokenAmount`. Nothing else
changes: same storage layout, same interface. This is what g8keep shipped: the deployed
`g8keepBondingCurve` ([verified source in `g8keepBondingCurveFactory` on Abstract](https://abscan.org/address/0x42b2c802205b908030bc374c1d30cc4997fc199a#code))
sets `bReserve.reserve0 = uint112(ethAmount)` and `bReserve.reserve1 = tokenAmount`.

```diff
     function _handleMigrationFailed(uint256 ethAmount, uint112 tokenAmount) internal {
         curveStatus = curveStatus | 1;
-        reserve0 = tokenAmount;
-        // @> VULN: token amount written into the ETH reserve
+        reserve0 = uint112(ethAmount);
+        // FIX: the ETH amount goes into the ETH reserve
         emit WroteReserve0(reserve0);
         // FIX: reserve0 = uint112(ethAmount); reserve1 = tokenAmount;
-        reserve1 = uint112(ethAmount);
+        reserve1 = tokenAmount;
         emit WroteReserve1(reserve1);
     }
```

**Why it stops the exploit.** The buy is priced from whatever the failed migration wrote into
the reserve slots. With the fix the curve records 5 WETH in `reserve0` and 500 G8 in `reserve1`,
so 1 WETH quotes 83.12 G8 (83124895781223945305 wei), the fair amount, instead of 0.00995 G8.
The PoC's `run()` requires the buyer to get less than a thousandth of the fair output, so it now
reverts with `buyer was not robbed`; the curve keeps its 5 WETH and the buyer its 1 WETH.

**Provenance.** Pashov's H-02 recommends exactly this swap. The report names a fixes-review
commit in g8keep's private `audit-v2` repository but links no per-finding fix; the verified
deployed curve confirms the fix shipped. The deployed function also derives the amounts itself
(contract ETH balance minus the pending sell value, and its own class-A token balance); only the
reserve-slot swap applies to this PoC, so the patch swaps the two assignments in place.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45307-h-02-incorrect-reserve-assignment-leads-to-reserve-mismatch.sol](patch/src/test/45307-h-02-incorrect-reserve-assignment-leads-to-reserve-mismatch.sol);
[test/45307-h-02-incorrect-reserve-assignment-leads-to-reserve-mismatch_patch.sol](test/45307-h-02-incorrect-reserve-assignment-leads-to-reserve-mismatch_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_one_eth_buys_dust` (control, original code) | PASS: 1 WETH buys less than 0.02 G8, fair quote above 80 G8, curve holds 6 WETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `buyer was not robbed`; curve keeps 5 WETH, buyer keeps 1 WETH and gets no G8; reserves recorded as 5 WETH / 500 G8 |
| `test_patched_failedMigrationBuyIsFair` (functionality) | PASS: after a failed migration a 1 WETH buy returns 83.12 G8, equal to the fair quote, and the curve receives the WETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed curve. "Go to the fix" stops where `reserve0` is stored as 5 WETH.

## How to reproduce

```bash
cd 45307-h-02-incorrect-reserve-assignment-leads-to-reserve-mismatch_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45307-h-02-incorrect-reserve-assignment-leads-to-reserve-mismatch.md
- Pashov review: https://github.com/pashov/audits/blob/master/team/md/g8keep-security-review_2024-12-12.md
