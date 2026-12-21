# OctoDeFi — anyone sets the deposit fee to 100% and takes the deposit

> **Vulnerability classes:** vuln/access-control/missing-modifier

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61597-missing-access-control-on-critical-feecontroller-setters-cyf.md -->
<!-- date: 2025-07 -->

## Key info

| | |
|---|---|
| **Protocol** | OctoDeFi |
| **Finding** | Cyfrin, AuditVault 61597 |
| **Vulnerable code** | `FeeController.setFunctionFeeConfig` |
| **Harm** | The executor sets the fee to 100% and takes 100e18 of the next deposit. |
| **Chain** | local synthetic |

## TL;DR

`setFunctionFeeConfig` is external and has no `onlyOwner`. The percentage cap is 10000 bps, so 100% is a legal value. The caller writes that fee for the deposit selector, then deposits the user's 100e18. The vault pays the whole amount to the executor. The control reverts the setter for a non-owner, and the same deposit leaves 100e18 in the vault.

## The vulnerable code

```solidity
function setFunctionFeeConfig(bytes4 _selector, FeeType _feeType, uint256 _feePercentage) external {
    if (_feePercentage > maxFeeLimits[_feeType]) {
        revert FeePercentageExceedLimit();
    }
    // @> VULN: no onlyOwner. The caller sets the deposit fee to 100%.
    functionFeeConfigs[_selector] = FeeConfig(_feeType, _feePercentage);
}
```

The fix is `onlyOwner` on the setter.

## Root cause

The admin setter checks the percentage against `maxFeeLimits` and does not check the caller. 10000 is inside the cap.

## Preconditions

`maxFeeLimits[Percent]` is 10000. The depositor holds 100e18 and has approved the vault. The caller is not the owner. One block.

## Attack walkthrough

1. The depositor is minted 100e18 and approves the vault.
2. The caller writes `deposit.selector` to fee type Percent and 10000 bps.
3. The stored fee reads back as 10000.
4. `deposit` pulls 100e18 and computes `fee = amount * 10000 / 10000`.
5. The vault transfers 100e18 to the executor. The vault and the depositor both end at 0.

## Diagrams

```mermaid
flowchart TD
    A["Depositor holds 100e18 and approved the vault"] --> B["Caller writes deposit fee to 10000 bps"]
    B --> C["VULN: setFunctionFeeConfig has no onlyOwner"]
    C --> D["deposit computes a fee of 100e18"]
    D --> E["Executor receives 100e18 and the vault keeps 0"]
```

## Impact

The executor takes 100e18 of the deposit. The depositor is left with 0. With `onlyOwner`, the setter reverts and the deposit stays in the vault.

## Remediation

Add `onlyOwner` to `setFunctionFeeConfig`, `setTokenGetter`, and `setGlobalTokenGetter`.

## Fix

**Restrict setFunctionFeeConfig to the FeeController owner.** `setFunctionFeeConfig` now reverts with `NotOwner` unless `msg.sender` is the owner. The constructor still takes no argument; `owner` is set to `0xB0B`, the same address the PoC's `FeeControllerFixed` control already uses, because this Exploit deploys `FeeController` and `owner = msg.sender` would leave the attacker as owner. Storage adds one `address public owner` after the existing mappings. `FeeControllerFixed` is unchanged. This is the `onlyOwner` gate OctoDeFi shipped ([PR 12](https://github.com/octodefi/strategy-builder-plugin/pull/12)).

```diff
 contract FeeController {
     mapping(FeeType => uint256) public maxFeeLimits;
     mapping(bytes4 => FeeConfig) public functionFeeConfigs;
+    // FIX: protocol owner. Exploit deploys FeeController, so owner is not msg.sender.
+    address public owner;
 
     constructor() {
         maxFeeLimits[FeeType.Percent] = 10000;
+        owner = address(0xB0B);
     }
 
     function setFunctionFeeConfig(bytes4 _selector, FeeType _feeType, uint256 _feePercentage) external {
+        if (msg.sender != owner) revert NotOwner();
         if (_feePercentage > maxFeeLimits[_feeType]) {
             revert FeePercentageExceedLimit();
         }
 
-        // @> VULN: no onlyOwner. The caller sets the deposit fee to 100%.
         functionFeeConfigs[_selector] = FeeConfig(_feeType, _feePercentage);
     }
 }
```

**Why it stops the exploit.** The attack calls `setFunctionFeeConfig(deposit.selector, Percent, 10000)` from the Exploit, then deposits the user's 100e18. The new check reverts that setter with `NotOwner` before `functionFeeConfigs` is written. `run()` reverts with it, the stored fee stays 0, and the executor's AST balance stays 0. The owner can still set a 100 bps fee: a 100e18 deposit then pays the caller 1e18 and leaves 99e18 in the vault.

**Provenance.** Cyfrin recommended `onlyOwner` on `setFunctionFeeConfig`, `setTokenGetter`, and `setGlobalTokenGetter`. OctoDeFi shipped that in [PR 12](https://github.com/octodefi/strategy-builder-plugin/pull/12) (commit `8951039`): those three functions gained `onlyOwner`, and Cyfrin verified the change. This reduction only has `setFunctionFeeConfig`, so only that setter is gated. The shipped contract is `Ownable` with a constructor `initialOwner`. This PoC's constructor takes no owner and the Exploit deploys `FeeController`, so the patched constructor keeps the empty argument list and assigns `owner` to `0xB0B`. The revert uses the file's existing `NotOwner` error rather than OpenZeppelin's Ownable string. No caller denylist.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61597-missing-access-control-on-critical-feecontroller-setters-cyf.sol](patch/src/test/61597-missing-access-control-on-critical-feecontroller-setters-cyf.sol);
[test/61597-missing-access-control-on-critical-feecontroller-setters-cyf_patch.sol](test/61597-missing-access-control-on-critical-feecontroller-setters-cyf_patch.sol)
runs the same `Exploit` against it.

```bash
cd 61597-missing-access-control-on-critical-feecontroller-setters-cyf_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_sets_100_percent_and_takes_deposit` (control, original code) | PASS: executor takes 100e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `NotOwner`; fee stays 0; executor balance 0 |
| `test_patched_ownerSetsFeeAndDepositPaysIt` (functionality) | PASS: a non-owner reverts; the owner sets 100 bps; a 100e18 deposit pays the caller 1e18 and leaves 99e18 in the vault |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `FeeController`. "Go to the fix" stops on the `if (msg.sender != owner) revert NotOwner()` that rejects the caller's `setFunctionFeeConfig`.

## How to reproduce

```bash
cd 61597-missing-access-control-on-critical-feecontroller-setters-cyf_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61597-missing-access-control-on-critical-feecontroller-setters-cyf.md
- Cyfrin report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-07-17-cyfrin-octodefi-v2.0.md
- Fix: https://github.com/octodefi/strategy-builder-plugin/pull/12
- Vulnerable function: `FeeController.setFunctionFeeConfig`, as quoted in the finding.
