# Bunni: amAmmFeeAmount keeps the hook fee and the referrer is paid again

> **Vulnerability classes:** `vuln/defi/fee-manipulation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/43541-c-02-fund-loss-because-of-wrong-amamm-fee-amount-pashov-audi.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | amAmm receives 100e18. The referrer receives 10e18. The hook, which should have kept 20e18, ends at 0 |
| **Vulnerable contract** | `BunniHook.beforeSwap` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | amAmm fee is snapshotted before the hook fee is removed |

## TL;DR

On a 1000e18 output with a 10 percent swap fee, the fee is 100e18 and the hook fee is 20e18. The code sets `amAmmFeeAmount = swapFeeAmount` and then subtracts the hook fee from `swapFeeAmount` only. The manager is paid 100e18. A referrer is also paid 10e18 out of the hook fee. The hook started with 10e18 of prior protocol fees plus the new 100e18 and finishes at 0.

## The vulnerable code

```solidity
amAmmFeeAmount = swapFeeAmount; // @> VULN: snapshot includes the hook fee that is subtracted next
hookFeesAmount = swapFeeAmount * hookFeeModifier / MODIFIER_BASE;
swapFeeAmount -= hookFeesAmount;
token.transfer(manager, amAmmFeeAmount);
```

```diff
- amAmmFeeAmount = swapFeeAmount;
  hookFeesAmount = swapFeeAmount * hookFeeModifier / MODIFIER_BASE;
  swapFeeAmount -= hookFeesAmount;
+ amAmmFeeAmount = swapFeeAmount;
```
Or subtract the referrer reward as well, which is the report's second option.

## Root cause

`amAmmFeeAmount` is a copy taken before the hook fee leaves `swapFeeAmount`, and nothing writes it again. The later transfer uses the stale copy. The referrer payment spends hook-fee tokens that are still inside that stale amount, so the same units are promised twice.

## Preconditions

- Swap fee is 10 percent of 1000e18, so 100e18 is pulled into the hook.
- Hook fee modifier is 20 percent, so the hook fee is 20e18. Referrer modifier is half of that, 10e18.
- The hook already holds 10e18 of prior protocol fees.

## Attack walkthrough

1. The swapper's 100e18 fee is pulled in. The hook holds 110e18.
2. `amAmmFeeAmount` is set to 100e18.
3. `swapFeeAmount` falls to 80e18. `amAmmFeeAmount` does not.
4. The manager transfer sends 100e18.
5. The referrer transfer sends 10e18.
6. The hook balance is 0. Fair accounting left 20e18 there and paid the manager 80e18.

## Diagrams

```mermaid
flowchart TD
    A["Swap fee of 100e18 is pulled into the hook"] --> B["VULN amAmmFeeAmount copies the full fee"]
    B --> C["swapFeeAmount drops by the 20e18 hook fee"]
    C --> D["Manager is paid the stale 100e18"]
    D --> E["Referrer is paid 10e18 from the same fee"]
    E --> F["Hook balance is 0 instead of 20e18"]
```

## Impact

The amAmm manager receives the protocol's 20e18 hook fee on top of the 80e18 swap fee, and the referrer is paid 10e18 that was not removed from the manager's amount. The hook's 10e18 of prior fees is consumed. The protocol is left with nothing from this swap.

## Fix

**Set amAmmFeeAmount after the hook fee is deducted from the swap fee.** `beforeSwap` now computes `hookFeesAmount`, subtracts it from `swapFeeAmount`, and only then writes `amAmmFeeAmount = swapFeeAmount`. Storage layout and the external interface are unchanged. This is the fix Bunni shipped ([commit 42c4be4](https://github.com/Bunniapp/bunni-v2/commit/42c4be45717ee93f6c375c5ce28aa25385e655a9)).

```diff
         swapFeeAmount = outputAmount * swapFee / SWAP_FEE_BASE;
-        amAmmFeeAmount = swapFeeAmount; // @> VULN: S3 snapshot includes the hook fee that is subtracted next
         hookFeesAmount = swapFeeAmount * hookFeeModifier / MODIFIER_BASE;
         swapFeeAmount -= hookFeesAmount; // S4
+        amAmmFeeAmount = swapFeeAmount; // FIX: set after the hook fee is deducted
         token.transfer(manager, amAmmFeeAmount);
```

**Why it stops the exploit.** On the same 1000e18 output, the swap fee is still 100e18 and the hook fee is still 20e18. `amAmmFeeAmount` is now 80e18, so the manager transfer sends 80e18. The referrer still receives 10e18, and the hook keeps 20e18 (the 10e18 of prior fees plus the 10e18 residual hook fee). The run's check `require(managerGot == 100e18, "amAmm fee")` reverts, the whole `run()` is rolled back, and the manager and referrer hold 0 while the hook keeps its 10e18 of prior fees.

**Provenance.** Pashov C-02 recommended either `amAmmFeeAmount = swapFeeAmount - hookFeesAmount` or `amAmmFeeAmount = swapFeeAmount - referrerRewardAmount`. Bunni shipped the first option in [commit 42c4be4](https://github.com/Bunniapp/bunni-v2/commit/42c4be45717ee93f6c375c5ce28aa25385e655a9): set `amAmmFeeAmount` to `swapFeeAmount` after `hookFeesAmount` has been deducted. The second option would still send the hook fee, minus the referrer reward, to the manager. The patch applies the shipped reorder to this PoC's `beforeSwap`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/43541-c-02-fund-loss-because-of-wrong-amamm-fee-amount-pashov-audi.sol](patch/src/test/43541-c-02-fund-loss-because-of-wrong-amamm-fee-amount-pashov-audi.sol); [test/43541-c-02-fund-loss-because-of-wrong-amamm-fee-amount-pashov-audi_patch.sol](test/43541-c-02-fund-loss-because-of-wrong-amamm-fee-amount-pashov-audi_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_amamm_takes_hook_fee_and_referrer_is_paid_again` (control, original code) | PASS: manager 100e18, referrer 10e18, hook 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `amAmm fee`; after rollback the hook keeps 10e18. Replaying the same swap pays the manager 80e18, the referrer 10e18, and leaves 20e18 on the hook |
| `test_patched_swapFeeSplitStillWorks` (honest swap) | PASS: 80e18 / 10e18 / 20e18 split; with a zero hook-fee modifier the manager receives the full 100e18 and the hook keeps its prior 10e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed hook. "Go to the fix" stops on the assignment that now writes `amAmmFeeAmount` from the reduced `swapFeeAmount`.

## How to reproduce

```bash
cd 43541-c-02-fund-loss-because-of-wrong-amamm-fee-amount-pashov-audi_exp
forge test -vv
```

`output.txt` is the captured passing run. The control test checks the recommended fix.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/43541-c-02-fund-loss-because-of-wrong-amamm-fee-amount-pashov-audi.md
- Report: https://github.com/pashov/audits/blob/master/team/md/Bunni-security-review-August.md
- Provenance: Pashov Bunni August review, report added 2024-11-05. BunniHookLogic.beforeSwap as quoted in the finding. timeless-fi/bunni-v2 commits 7faae471 and 95f4270a.
