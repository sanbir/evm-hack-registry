# QuantAMM: uplift admin fee rounds the denominator first

> **Vulnerability classes:** `vuln/arithmetic/division-before-multiply` · `vuln/arithmetic/precision-loss`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49683-loss-of-fees-for-router-upliftonlyexample-due-to-division-ro.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Admin is paid 1000 of a 1000 token hook fee. The router is paid 0 instead of 400 |
| **Vulnerable contract** | `UpliftOnlyExample.onAfterSwap` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (the admin payee) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |

## TL;DR

`adminFee = hookFee / (1e18 / quantAMMFeeTake)` floors the denominator before the second division. At the report's 60% row, `quantAMMFeeTake` is `0.6e18`, `1e18 / 0.6e18` is 1, and the admin fee is the entire hook fee. On a 1000 token fee the admin receives 1000 and the router receives 0. `hookFee * quantAMMFeeTake / 1e18` pays the admin 600 and the router 400.

## The vulnerable code

```solidity
if (quantAMMFeeTake > 0) {
    if (fixedMode) {
        adminCut = hookFee * quantAMMFeeTake / WAD;
    } else {
        adminCut = hookFee / (WAD / quantAMMFeeTake); // @> VULN: denominator floors, so a 60% take becomes 100%
    }
    ownerCut = hookFee - adminCut;
}
adminFee = adminCut;
ownerFee = ownerCut;
```

The report's replacement:

```solidity
uint256 adminFee = hookFee * quantAMMFeeTake / 1e18;
```

## Root cause

Integer division rounds toward zero on every operator. `1e18 / 0.6e18` is not 1.666. It is 1. Dividing the hook fee by 1 leaves nothing for `ownerFee`. The same table in the report shows the break getting worse above 50%: at `0.5001e18` the denominator is also 1 and the router loss is almost the entire fee. 60% is used here because the published table gives a router loss of `0.4 * hookFee`.

## Preconditions

- `quantAMMFeeTake` is `0.6e18`.
- The hook holds 1000 tokens of hook fee when `onAfterSwap` runs.
- The admin and the router are different accounts.

## Attack walkthrough

1. `onAfterSwap` reads a hook fee of 1000.
2. The unfixed branch divides by `1e18 / 0.6e18`, which is 1.
3. `adminFee` is stored as 1000. `ownerFee` is stored as 0.
4. The admin transfer sends 1000. The router transfer is skipped.
5. The control multiplies first. The admin receives 600 and the router receives 400.

## Diagrams

```mermaid
flowchart TD
    A["Hook holds a 1000 token fee"] --> B["quantAMMFeeTake is 60 percent"]
    B --> C["VULN divides by 1e18 over 0.6e18"]
    C --> D["Denominator floors to 1"]
    D --> E["Admin is paid 1000"]
    E --> F["Router is paid 0"]
    B --> G["Control multiplies before dividing"]
    G --> H["Admin is paid 600 and router is paid 400"]
```

## Impact

The router loses 400 tokens on this settlement, which is the whole owner share of a 60% take. The admin is paid 1000 instead of 600. The report's table shows the same formula zeroes the router share for every take from just over 50% through 90%.

## Fix

**Multiply the hook fee by the take before dividing by 1e18.** The admin cut in `onAfterSwap`
becomes `hookFee * quantAMMFeeTake / WAD` instead of `hookFee / (WAD / quantAMMFeeTake)`. That
one line is the whole change: storage layout, constructor and interface are untouched. This is
the fix QuantAMM shipped ([commit c742f09, "H-06 admin fee divide"](https://github.com/QuantAMMProtocol/QuantAMM-V1/commit/c742f09fea9980a93046148fa8805145cc507ba8)).

```diff
             if (fixedMode) {
                 // FIX: multiply before dividing
                 adminCut = hookFee * quantAMMFeeTake / WAD;
             } else {
-                adminCut = hookFee / (WAD / quantAMMFeeTake); // @> VULN: denominator floors, so a 60% take becomes 100%
+                adminCut = hookFee * quantAMMFeeTake / WAD; // FIX: multiply before dividing, so a 60% take is 60%
             }
             ownerCut = hookFee - adminCut;
```

**Why it stops the exploit.** The loss comes from flooring `1e18 / 0.6e18` to 1 before the fee is
divided by it. Multiplying first applies the 60% take at full precision: on the 1000 token fee the
admin cut is `1000e18 * 0.6e18 / 1e18 = 600e18` and the router keeps 400e18. The PoC's `run()`
checks that the admin was paid the whole 1000, so on the patched hook it reverts with
`admin took 1000` and nothing is settled. Settling the same state again pays the admin 600 and
the router 400.

**Provenance.** QuantAMM's commit c742f09 (branch `uplift-only-corrections`) replaces
`hookFee / (1e18 / quantAMMFeeTake)` with `hookFee * quantAMMFeeTake / 1e18` in
`UpliftOnlyExample.onAfterSwap`, which is also the Codehawks report's recommendation. The same
commit adds a 1-wei adjustment to the exit-fee path in `onAfterRemoveLiquidity`; that part is
unrelated to this finding and the PoC has no such path, so only the `onAfterSwap` line is adopted.
The PoC's `fixedMode` branch already held the fixed formula and is left as it is.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49683-loss-of-fees-for-router-upliftonlyexample-due-to-division-ro.sol](patch/src/test/49683-loss-of-fees-for-router-upliftonlyexample-due-to-division-ro.sol);
[test/49683-loss-of-fees-for-router-upliftonlyexample-due-to-division-ro_patch.sol](test/49683-loss-of-fees-for-router-upliftonlyexample-due-to-division-ro_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_sixty_percent_take_pays_admin_everything` (control, original code) | PASS: admin fee 1000, router fee 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `admin took 1000`; the hook keeps the 1000 fee, then settles 600 to the admin and 400 to the router |
| `test_patched_feeSplitMatchesTake` (functionality) | PASS: the split equals `hookFee * take / 1e18` at 0%, 10%, 30%, 40%, 50%, 50.01%, 60%, 90% and 100% |
| `test_patched_fixedModeUnchanged` (functionality) | PASS: the `fixedMode` branch still splits 600 / 400 |
| `testFuzz_patched_splitConservesFee` (fuzz, 256 runs) | PASS: admin cut is the exact multiply-first share and the two cuts add up to the fee |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed hook. "Go to the fix" stops on the admin cut line, which now
computes 600e18 instead of 1000e18.

## How to reproduce

```bash
cd 49683-loss-of-fees-for-router-upliftonlyexample-due-to-division-ro_exp
forge test -vv
```

`test_exploit_sixty_percent_take_pays_admin_everything` asserts admin fee 1000 and router fee 0. `test_control_multiply_first_splits_60_40` asserts 600 and 400.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49683-loss-of-fees-for-router-upliftonlyexample-due-to-division-ro.md
- Blamed line: https://github.com/Cyfrin/2024-12-quantamm/blob/main/pkg/pool-hooks/pkg/pool-hooks/contracts/hooks-quantamm/UpliftOnlyExample.sol#L335
