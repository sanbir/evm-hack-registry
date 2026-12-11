# QuantAMM: the uplift hook locks the owner swap fee in itself

> **Vulnerability classes:** `vuln/dos/frozen-funds` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49688-owner-fee-will-be-locked-in-upliftonlyexample-contract-due-t.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1 token of owner fee locked in `UpliftOnlyExample`. Owner balance stays 0 |
| **Vulnerable contract** | `UpliftOnlyExample.onAfterSwap` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `sendTo` pays `address(this)` and the hook has no withdraw |

## TL;DR

`onAfterSwap` tells the vault to send the owner fee to the hook contract. The hook never exposes a transfer out. After a swap that charges 1 token, the hook holds that token and the owner balance is still 0. Sending the same fee to `owner()` leaves the hook empty.

## Background

CodeHawks contest on Cyfrin's December 2024 QuantAMM repository. `UpliftOnlyExample.onAfterSwap` is the post-swap hook. The report's Foundry log showed the hook USDC balance rising to 1e18 while the owner stayed at 0.

## The vulnerable code

```solidity
if (ownerFee > 0) {
    // @> VULN: owner fee is sent to this hook, which has no function that can transfer it out
    _vault.sendTo(feeToken, address(this), ownerFee);
    emit SwapHookFeeCharged(address(this), feeToken, ownerFee);
}
```

`Vault.sendTo` transfers `ownerFee` of `feeToken` from the vault to the `to` argument. That argument is `address(this)`.

## Root cause

The recipient is the hook, not `owner()`. No later function moves tokens out of the hook.

## Preconditions

- The vault holds at least the fee. This run prefunds 1 token.
- A swap calls `onAfterSwap` with `ownerFee` of 1 token. Any caller of the hook can do that. The owner is not required.

## Attack walkthrough

1. `onAfterSwap` is called with a 1 token fee.
2. `sendTo` transfers that token from the vault to the hook.
3. The hook balance is 1 token. The owner balance is 0. The vault balance is 0.
4. The control hook passes `owner()` as the recipient. The owner receives the token and the hook stays empty.

## Diagrams

```mermaid
flowchart TD
    A["Swap charges a 1 token owner fee"] --> B["onAfterSwap calls vault sendTo"]
    B --> C["VULN recipient is the hook itself"]
    C --> D["Hook balance becomes 1 token"]
    D --> E["Owner balance stays 0 and no withdraw exists"]
    B --> F["Control sends the same fee to owner"]
    F --> G["Owner receives 1 token and the hook stays empty"]
```

## Impact

Every owner fee charged by this hook is stuck in the contract. The owner cannot collect it. This run locks 1 token. The same path locks every later fee.

## Remediation

Call `_vault.sendTo(feeToken, owner(), ownerFee)`.

## Fix

**Send the owner fee to the owner instead of the hook.** `onAfterSwap` passes `owner` to
`_vault.sendTo` instead of `address(this)`, and the `SwapHookFeeCharged` event names the same
recipient. Nothing else changes: the storage layout, the interface and the vault are as before.

```diff
     function onAfterSwap(address feeToken, uint256 ownerFee) external {
         if (ownerFee > 0) {
-            // @> VULN: owner fee is sent to this hook, which has no function that can transfer it out
-            _vault.sendTo(feeToken, address(this), ownerFee);
-            emit SwapHookFeeCharged(address(this), feeToken, ownerFee);
+            // FIX: the owner fee goes to owner(); the hook has no way to move tokens out
+            _vault.sendTo(feeToken, owner, ownerFee);
+            emit SwapHookFeeCharged(owner, feeToken, ownerFee);
         }
     }
```

**Why it stops the exploit.** The harm is the 1 token fee landing in a hook that cannot transfer it
out. With the fix the vault pays that token straight to the owner, so the hook balance stays 0. The
run's check that the hook holds the fee (`require(hookBalance == FEE)`) reverts with
`fee locked in hook` and the run is rolled back. Repeating the same swap outside the exploit's
check credits the owner 1e18 and leaves the hook at 0.

**Provenance.** The finding's recommendation: `_vault.sendTo(feeToken, owner(), ownerFee)`. In this
PoC `owner` is a public state variable, so the patch reads it directly; the event's recipient
argument changes with it so the log matches the transfer. No protocol fix was found:
`UpliftOnlyExample.sol` on the `main` branch of
[QuantAMMProtocol/QuantAMM-V1](https://github.com/QuantAMMProtocol/QuantAMM-V1/blob/main/pkg/pool-hooks/contracts/hooks-quantamm/UpliftOnlyExample.sol)
still sends the owner fee to `address(this)` (checked 2026-12-11).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49688-owner-fee-will-be-locked-in-upliftonlyexample-contract-due-t.sol](patch/src/test/49688-owner-fee-will-be-locked-in-upliftonlyexample-contract-due-t.sol);
[test/49688-owner-fee-will-be-locked-in-upliftonlyexample-contract-due-t_patch.sol](test/49688-owner-fee-will-be-locked-in-upliftonlyexample-contract-due-t_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_owner_fee_locked_in_hook` (control, original code) | PASS: hook holds 1e18, owner holds 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `fee locked in hook`; the same swap then pays the owner 1e18 and leaves the hook at 0 |
| `test_patched_feesAccrueToOwnerAcrossSwaps` (functionality) | PASS: a zero fee moves nothing; fees of 1 and 2 tokens give the owner 3e18, the hook 0, the vault 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same swap against the fixed hook. "Go to the fix" stops on the `sendTo` call that now names the owner.

## How to reproduce

```bash
cd 49688-owner-fee-will-be-locked-in-upliftonlyexample-contract-due-t_exp
forge test -vv
```

`test_exploit_owner_fee_locked_in_hook` asserts the hook holds 1 token and the owner holds 0. `test_control_fee_reaches_owner` asserts the reverse. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49688-owner-fee-will-be-locked-in-upliftonlyexample-contract-due-t.md
- Hook: https://github.com/Cyfrin/2024-12-quantamm/blob/a775db4273eb36e7b4536c5b60207c9f17541b92/pkg/pool-hooks/contracts/hooks-quantamm/UpliftOnlyExample.sol
