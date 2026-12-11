# Cod3x: a flash loan pulls 1000 out of the vault and `handleRepayment` never puts it back

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49181-dosing-vault-rehypothecation-through-flashloans-spearbit-non.md -->
<!-- date: 2024-12 -->

## Key info

| | |
|---|---|
| **Protocol** | Cod3x Lend |
| **Finding** | Spearbit, AuditVault 49181 |
| **Vulnerable code** | `AToken.handleRepayment` |
| **Harm** | A flash loan pulls 1000 from the rehypothecation vault. Repayment leaves that 1000 on the aToken. The vault balance is 0, so the depositor's withdraw of 1000 reverts. The control aToken blocks the flash path and the depositor withdraws 1000 |
| **Chain** | local synthetic |

## TL;DR

`transferUnderlyingTo` calls `_rebalance(amount)`, which pulls the underlying out of the vault, then transfers it to the flash-loan borrower. `handleRepayment` only does `_underlyingAmount = _underlyingAmount + amount`. The repaid tokens sit on the aToken. The vault is empty, and the depositor still has a 1000 credit, so `withdraw` reverts with `vault empty`. The control `transferUnderlyingTo` reverts with `flash blocked` before any pull, and that depositor withdraws 1000.

## The vulnerable code

```solidity
function transferUnderlyingTo(address target, uint256 amount) external returns (uint256) {
    _rebalance(amount);
    _underlyingAmount = _underlyingAmount - amount;
    IERC20(_underlyingAsset).safeTransfer(target, amount);
    return amount;
}

function handleRepayment(address user, address onBehalfOf, uint256 amount) external {
    // @> VULN: repayment does not return the tokens to the vault, so the depositor cannot withdraw
    _underlyingAmount = _underlyingAmount + amount;
}
```

The report says `_rebalance` should not run on the ordinary repayment and liquidation paths, because a paused vault or a deposit cap would DoS those flows. It should run for the flash-loan return so the vault is refilled. This reduction blocks the flash path in the control instead, which is the same end state for the depositor: the vault is not drained.

## Root cause

The outbound flash-loan leg moves tokens from the vault to the borrower. The inbound leg updates an accounting variable and does not move tokens. After a repaid flash loan the aToken's token balance and `_underlyingAmount` agree, and the vault's token balance does not. Anyone whose credit still points at the vault cannot withdraw.

## Preconditions

The vault holds 1000 of the depositor's underlying and the aToken's `_underlyingAmount` is 1000. The borrower is the caller. The flash loan is 1000, repaid in the same call with a plain `transfer` into the aToken followed by `handleRepayment`. `run()` does not warp.

## Attack walkthrough

1. Deposit 1000 into the vault and book 1000 on the aToken.
2. `transferUnderlyingTo` pulls 1000 from the vault and sends it to the borrower. The vault balance is 0.
3. The borrower transfers 1000 back to the aToken and calls `handleRepayment`.
4. `_underlyingAmount` returns to 1000. The vault is still empty.
5. `withdraw(1000)` reverts at `vault empty`. The depositor receives 0. The aToken holds 1000.
6. On the control vault, `transferUnderlyingTo` reverts with `flash blocked`. The vault still holds 1000. `withdraw` pays the depositor 1000.

## Diagrams

```mermaid
flowchart TD
    A["Depositor puts 1000 in the vault"] --> B["transferUnderlyingTo calls _rebalance"]
    B --> C["Vault pulls 1000 to the aToken and on to the borrower"]
    C --> D["Borrower repays 1000 to the aToken"]
    D --> E["VULN: handleRepayment only adds 1000 to _underlyingAmount"]
    E --> F["Vault balance is 0 and withdraw reverts"]
    F --> G["Control flash path reverts and the depositor withdraws 1000"]
```

## Impact

The depositor cannot withdraw 1000. Those tokens sit on the aToken after a fully repaid flash loan. The next rehypothecation that expects the vault to hold the deposit also fails. The control path never pulls, and the depositor receives 1000.

## Fix

**Put the repaid underlying back into the vault in handleRepayment.** `handleRepayment` still
books the repayment in `_underlyingAmount`, and then transfers the repaid amount from the aToken
back into the rehypothecation vault. Nothing else changes: same storage layout, same interface,
and `transferUnderlyingTo` still pulls from the vault as before. This is the reduction of the fix
Cod3x shipped: `_rebalance(0)` at the end of `AToken.handleRepayment`
([commit c5b28c1](https://github.com/Astera-Finance/astera/commit/c5b28c181ffee86d85480a49b1d88251ab7eaf92)).

```diff
     function handleRepayment(address user, address onBehalfOf, uint256 amount) external {
         user;
         onBehalfOf;
-        // @> VULN: repayment does not return the tokens to the vault, so the depositor cannot withdraw
         _underlyingAmount = _underlyingAmount + amount;
+        IERC20(_underlyingAsset).safeTransfer(address(vault), amount); // FIX: refill the vault, as Cod3x's _rebalance(0)
     }
```

**Why it stops the exploit.** The flash loan's outbound leg still pulls 1000 out of the vault
for the length of the loan. The inbound leg now moves the repaid 1000 back into the vault too,
not only into the accounting. After the repayment the vault holds 1000 again, the aToken holds 0,
and `_underlyingAmount` is 1000. The depositor's `withdraw(1000)` pays out. The run's own check
that the withdraw was blocked (`require(withdrawBlocked, ...)`) then reverts with
`depositor withdrew from an empty vault`, and the whole run is rolled back.

**Provenance.** Cod3x Lend's repository is now public as Astera
([Astera-Finance/astera](https://github.com/Astera-Finance/astera)). Commit c5b28c1
("Rehypothecation fuzzing + handleRepayment fixed") adds `_rebalance(0);` after
`_underlyingAmount = _underlyingAmount + amount;` in `handleRepayment`. The commit the Spearbit
report cites, [4605e906](https://github.com/Astera-Finance/astera/commit/4605e90666f97517dd3b873de58211b669966079)
("Spearbit fix: H61 (2)"), wraps the vault `deposit`/`withdraw` inside `_rebalance` in
`try`/`catch`. Spearbit recommended rebalancing only on flash loans because a paused or capped
vault would make repayments and liquidations revert. Cod3x kept the rebalance on every repayment
and made a vault failure skip the rebalance instead. In this reduction `_rebalance` only pulls
from the vault, and the vault cannot be paused or capped. So the deposit direction of
`_rebalance(0)` is written directly as a transfer of the repaid amount back to the vault, and
there is no failure to catch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49181-dosing-vault-rehypothecation-through-flashloans-spearbit-non.sol](patch/src/test/49181-dosing-vault-rehypothecation-through-flashloans-spearbit-non.sol);
[test/49181-dosing-vault-rehypothecation-through-flashloans-spearbit-non_patch.sol](test/49181-dosing-vault-rehypothecation-through-flashloans-spearbit-non_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_repaymentLeavesTheVaultEmpty` (control, original code) | PASS: vault 0, 1000 stuck on the aToken, the depositor's withdraw blocked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `depositor withdrew from an empty vault`. Replaying the same steps, the vault holds 1000 after the repayment, the aToken 0, and the depositor withdraws 1000 |
| `test_patched_flashLoansStillWork` (functionality) | PASS: two 400 flash loans in a row. Each time the borrower receives 400, `_underlyingAmount` drops to 600 and returns to 1000, and the vault is back at 1000. The depositor then withdraws 1000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed aToken. "Go to the fix" stops on the transfer that puts the repaid
1000 back into the vault.

## How to reproduce

```bash
cd 49181-dosing-vault-rehypothecation-through-flashloans-spearbit-non_exp
forge test -vv
```

`run()` does not warp. The vulnerable vault ends at 0. The control depositor is paid 1000.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49181-dosing-vault-rehypothecation-through-flashloans-spearbit-non.md
- Spearbit Cod3x review (December 2024): https://github.com/spearbit/portfolio/blob/master/pdfs/Cod3x-Spearbit-Security-Review-December-2024.pdf
- The report locates the bug at `AToken.sol` line 388 and says Cod3x fixed it in commit `4605e906`, verified by Spearbit.
