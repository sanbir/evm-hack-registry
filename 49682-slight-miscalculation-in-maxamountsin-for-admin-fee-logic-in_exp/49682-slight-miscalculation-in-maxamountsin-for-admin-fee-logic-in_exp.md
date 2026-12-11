# Removing QuantAMM liquidity reverts on a 1 wei admin-fee cap and locks 1,000 tokens

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/arithmetic/rounding-direction

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49682-slight-miscalculation-in-maxamountsin-for-admin-fee-logic-in.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1,000 tokens stay in the vault. The LP receives 0 |
| **Vulnerable contract** | `UpliftOnlyExample.onAfterRemoveLiquidity` |
| **Attacker EOA** | `0x0000000000000000000000000000000000049682` (any LP) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `maxAmountsIn` is `mulDown` of the admin fee, 1 wei under the vault |

## TL;DR

When the admin fee is non-zero, `onAfterRemoveLiquidity` redeposits that fee with `addLiquidity`. `maxAmountsIn` is `exitFee.mulDown(adminFeePercent)`, which rounds down. The vault's proportional add rounds the required amount up. Here the cap is 1 wei and the vault wants 2. `AmountInAboveMax` reverts the whole withdrawal, so the LP's 1,000 tokens never leave the vault. Adding 1 wei to the cap lets the same exit pay the LP 1,000 minus the 2 wei fee.

## Background

Cyfrin's December 2024 QuantAMM contest. `UpliftOnlyExample.onAfterRemoveLiquidity` charges an uplift fee and, when `adminFeePercent > 0`, adds the admin slice back as proportional liquidity. The vault favors itself by one rounding step. The hook's cap does not.

## The vulnerable code

```solidity
if (localData.adminFeePercent > 0) {
    // @> VULN: maxAmountsIn is mulDown of the admin fee, 1 wei under the vault's proportional amountInRaw
    vault.addLiquidity(
        AddLiquidityParams({
            pool: localData.pool,
            to: vault.getQuantAMMAdmin(),
            maxAmountsIn: localData.accruedQuantAMMFees,
            minBptAmountOut: mulDown(localData.feeAmount, localData.adminFeePercent) / 1e18,
            kind: PROPORTIONAL,
            userData: bytes("")
        })
    );
}
```

`accruedQuantAMMFees[0]` is `mulDown(2, 0.5e18) = 1`. `minBptAmountOut` is 2. The vault computes `balance * 2 / supply = 2` and reverts because 2 > 1.

## Root cause

The hook rounds the fee down and the vault rounds the matching deposit up. The two numbers are not the same value, and the vault treats any excess as a hard revert rather than a smaller fill.

## Preconditions

- `adminFeePercent` is greater than 0. This run uses 50 percent.
- The LP has liquidity in the pool. This run uses 1,000 tokens.
- Anyone who can remove liquidity hits the revert. No separate admin transaction is required at exit time.

## Attack walkthrough

1. 1,000 tokens sit in the vault. The admin-fee cap computed by `mulDown` is 1 wei.
2. `removeLiquidity` calls `onAfterRemoveLiquidity`.
3. `addLiquidity` asks for 2 wei and the cap is 1.
4. The vault reverts `AmountInAboveMax`.
5. The hook catches the revert. The LP is paid 0. The 1,000 tokens stay in the vault.
6. The control adds 1 wei to `maxAmountsIn`. The exit pays the LP 998 tokens and leaves the 2 wei fee.

## Diagrams

```mermaid
flowchart TD
    A["LP holds 1,000 tokens in the vault and adminFeePercent is set"] --> B["removeLiquidity charges the admin fee"]
    B --> C["VULN: maxAmountsIn is mulDown, which is 1 wei"]
    C --> D["Vault proportional amountInRaw rounds up to 2 wei"]
    D --> E["AmountInAboveMax reverts and the 1,000 tokens stay locked"]
    B --> F["Control adds 1 wei to the cap"]
    F --> G["Control pays the LP 1,000 minus the 2 wei fee"]
```

## Impact

The LP cannot exit. All 1,000 tokens remain in the vault and the user balance stays 0. Every later removal with a non-zero admin fee hits the same revert. The control completes the exit and returns the principal minus the 2 wei fee.

## Remediation

Raise `maxAmountsIn` by 1 wei before the proportional `addLiquidity`, or lower `minBptAmountOut` so the vault's rounded-up amount fits under the cap. Do not let that revert abort the user's withdrawal.

## Fix

**Add a 1 wei buffer to the admin-fee maxAmountsIn and take it from the LP's amount out.** Inside
the `adminFeePercent > 0` branch of `onAfterRemoveLiquidity`, before the proportional
`addLiquidity`, each `accruedQuantAMMFees` entry gains 1 wei and the hook-adjusted amount out loses
1 wei. The `mulDown` rounding, the storage layout and the interface are unchanged. One model repair
goes with it: the PoC's `removeLiquidity` paid the LP with `token.transfer` from the hook, which
holds no tokens, so even a successful callback would have underflowed. The patched copy pays the
hook-adjusted amount from the vault with the file's existing `vault.pay`, as the Balancer V3 vault
pays `hookAdjustedAmountsOutRaw`. This is the fix QuantAMM committed
([QuantAMM-V1 commit c742f09](https://github.com/QuantAMMProtocol/QuantAMM-V1/commit/c742f09fea9980a93046148fa8805145cc507ba8)).

```diff
         if (localData.adminFeePercent > 0) {
-            // @> VULN: maxAmountsIn is mulDown of the admin fee, 1 wei under the vault's proportional amountInRaw
+            // FIX: 1 wei buffer on maxAmountsIn for the vault's round-up, taken from the LP's amount out
+            for (uint256 i = 0; i < localData.accruedQuantAMMFees.length; i++) {
+                localData.accruedQuantAMMFees[i] += 1;
+                adjusted[i] -= 1;
+            }
             vault.addLiquidity(
                 AddLiquidityParams({
                     pool: localData.pool,
```

```diff
     function removeLiquidity(address user, uint256 bptIn) external returns (bool paid) {
-        try this.onAfterRemoveLiquidity(user, bptIn) returns (bool, uint256[] memory) {
-            token.transfer(user, bptIn);
+        try this.onAfterRemoveLiquidity(user, bptIn) returns (bool, uint256[] memory adjusted) {
+            vault.pay(user, adjusted[0]); // the vault pays out the hook-adjusted amount (the hook holds no tokens)
             paid = true;
             lastRemoveReverted = false;
```

**Why it stops the exploit.** The lock comes from `addLiquidity` reverting `AmountInAboveMax` because
the cap is `mulDown(2, 0.5e18) = 1` while the vault rounds the proportional amount in up to 2. With
the buffer the cap is 2, the vault books the 2 wei admin-fee add and mints 2 BPT, and the callback
returns. `removeLiquidity` completes and the LP is paid 1,000 tokens minus the 1 wei buffer
(999999999999999999999 wei); 1 wei stays in the vault. The run's own check that the removal was
locked (`require(!removed)`) then reverts with `removed`, so the run is rolled back.

**Provenance.** QuantAMM commit
[c742f09](https://github.com/QuantAMMProtocol/QuantAMM-V1/commit/c742f09fea9980a93046148fa8805145cc507ba8)
on the `uplift-only-corrections` branch adds exactly the auditor's first recommendation:
`accruedQuantAMMFees[i] += 1` and `hookAdjustedAmountsOutRaw[i] -= 1` before the admin-fee
`addLiquidity`. The same commit also changes an unrelated swap-fee split, which is not part of this
patch. Later commits on that branch replace the admin-fee `addLiquidity` with a vault `sendTo` and
`mulUp` rounding. The payout change in `removeLiquidity` is ours and only repairs the model.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49682-slight-miscalculation-in-maxamountsin-for-admin-fee-logic-in.sol](patch/src/test/49682-slight-miscalculation-in-maxamountsin-for-admin-fee-logic-in.sol);
[test/49682-slight-miscalculation-in-maxamountsin-for-admin-fee-logic-in_patch.sol](test/49682-slight-miscalculation-in-maxamountsin-for-admin-fee-logic-in_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_admin_fee_rounds_remove_into_a_full_lock` (control, original code) | PASS: `amountInRaw` 2 vs cap 1, removal reverts, 1,000 tokens locked, LP receives 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `removed`; replaying its calls, the removal completes, the LP is paid 999999999999999999999 wei, 1 wei stays in the vault, the vault books 2 wei and 2 BPT for the admin fee |
| `test_patched_adminFeeAddedAndLpsExit` (functionality) | PASS: the callback returns 1,000 tokens minus 1 wei and mints 2 admin BPT; two LPs exit in a row, each paid 1,000 tokens minus 1 wei |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the line that adds the 1 wei buffer to
the admin-fee cap.

## How to reproduce

```bash
cd 49682-slight-miscalculation-in-maxamountsin-for-admin-fee-logic-in_exp
forge test -vv
```

`test_exploit_admin_fee_rounds_remove_into_a_full_lock` asserts a 1 wei gap and a 1,000 token lock. `test_control_one_wei_buffer_lets_the_user_exit` asserts the user receives 1,000 minus 2 wei. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49682-slight-miscalculation-in-maxamountsin-for-admin-fee-logic-in.md
- Blamed lines: https://github.com/Cyfrin/2024-12-quantamm/blob/a775db4273eb36e7b4536c5b60207c9f17541b92/pkg/pool-hooks/contracts/hooks-quantamm/UpliftOnlyExample.sol#L541
