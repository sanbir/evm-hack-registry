# Nexus: LidoStrategy can stake ETH and cannot return it

> **Vulnerability classes:** `vuln/dos/frozen-funds` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44983-h-03-lack-of-withdrawal-functionality-in-strategy-contracts.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 10 stETH stuck in DepositETH. The depositor gets 0 ETH back |
| **Vulnerable contract** | `DepositETH.executeStrategies` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Strategy delegatecall with no withdraw |

## TL;DR

`DepositETH.executeStrategies` delegatecalls whatever the executor passes, and the Lido strategy only implements `stake`. Staking 10 ETH mints 10 stETH to the vault. The redemption delegatecall to `withdraw` reverts `CallFailed`. The depositor's ETH balance stays 0. A strategy that implements `withdraw` unwraps the stETH back into 10 ETH.

## Background

Pashov Audit Group's Nexus review of 29 November 2024, finding H-03. `LidoStrategy` and `DSRStrategy` take deposits and have no function that returns the asset plus yield. Share redemptions cannot be met.

## The vulnerable code

```solidity
(bool success, bytes memory returndata) =
    _executionData[i].strategy.delegatecall(_executionData[i].executionData); // @> VULN
if (!success) {
    if (returndata.length == 0) revert CallFailed();
}
```

`LidoStrategy.stake` burns the vault's ETH token and mints stETH to the vault, because the delegatecall's `address(this)` is the vault. There is no `withdraw`.

The fix is a `withdraw` that burns stETH and mints the ETH token back, and a redeem path that delegatecalls it.

## Root cause

The only strategy code the vault can run moves assets out of the redeemable token. Nothing moves them back, and a failed delegatecall reverts instead of returning funds.

## Preconditions

- `strategyExecutor` is the caller. The Lido strategy is registered.
- The depositor has approved 10 ETH tokens. The strategy has `stake` and does not have `withdraw`.

## Attack walkthrough

1. Deposit pulls 10 ETH tokens into the vault and mints 10 shares.
2. `stake` runs by delegatecall. The vault's ETH balance becomes 0 and its stETH balance becomes 10.
3. Redeem builds `withdraw(address,address,uint256)` and delegatecalls it.
4. The strategy has no such function. Returndata is empty, so the vault reverts `CallFailed`.
5. The low-level call is caught. stETH is still 10 and the depositor still has 0 ETH.

## Diagrams

```mermaid
flowchart TD
    A["Depositor sends 10 ETH into DepositETH"] --> B["executeStrategies delegatecalls LidoStrategy.stake"]
    B --> C["Vault holds 10 stETH and 0 ETH"]
    C --> D["VULN redeem delegatecalls a withdraw that does not exist"]
    D --> E["CallFailed reverts"]
    E --> F["10 stETH stays in the vault and the depositor gets nothing"]
```

## Impact

The depositor cannot redeem. 10 stETH is stuck on `DepositETH` and the ETH token balance of the depositor is 0. The control strategy's `withdraw` returns the 10 ETH token to the vault and burns the stETH.

## Fix

**Give LidoStrategy a withdraw that unwinds stETH back into the vault.** `LidoStrategy` gains
`withdraw(address,address,uint256)`. Like `stake` it runs by delegatecall in the vault's context:
it burns the vault's stETH and mints the same amount of the ETH token back to the vault. That is
the only change: `DepositETH`, its delegatecall loop, `stake`, the storage layout and the
existing interface are as before.

```diff
         Token(ethToken).burn(address(this), bal);
         Token(steth).mint(address(this), bal);
     }
+
+    // FIX: the vault can unwind the position. Delegatecalled like stake, so it burns the
+    // vault's stETH and returns the same amount of the ETH token to the vault.
+    function withdraw(address ethToken, address steth, uint256 amount) external {
+        Token(steth).burn(address(this), amount);
+        Token(ethToken).mint(address(this), amount);
+    }
 }
```

**Why it stops the exploit.** The harm is the redeem step: the vault delegatecalls
`withdraw(address,address,uint256)` on a strategy that has no such function, the call returns
empty data, `CallFailed` reverts and the 10 stETH stays on `DepositETH`. With the fix the
selector matches, the 10 stETH is burned and 10 of the ETH token returns to the vault, so the
redeem succeeds. The run's own check that the redeem failed (`require(redeemReverted)`) then
reverts with `withdraw delegatecall should revert` and the whole run is rolled back. Driving the
same deposit, stake and redeem as the executor, the vault ends with 10 ETH and 0 stETH, backing
the depositor's 10 shares.

**Provenance.** Pashov Audit Group's recommendation for H-03: implement withdrawal functionality
in `LidoStrategy` and `DSRStrategy` so the vaults can retrieve the deposits and rewards. The report
names a fixes-review commit (`df7a1d6`) in `Nexus-2023/NativeYield`, but that repository is not
public, so the shipped code could not be checked and the report gives no per-finding status. In
this model stETH is a mintable token, so `withdraw` is the exact inverse of `stake` (1:1). On
mainnet it would have to go through Lido's withdrawal queue (request, then claim) or a
secondary-market swap, as the report notes. Only `LidoStrategy` is patched; the DSR half of the
finding has no contract in this PoC.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44983-h-03-lack-of-withdrawal-functionality-in-strategy-contracts.sol](patch/src/test/44983-h-03-lack-of-withdrawal-functionality-in-strategy-contracts.sol);
[test/44983-h-03-lack-of-withdrawal-functionality-in-strategy-contracts_patch.sol](test/44983-h-03-lack-of-withdrawal-functionality-in-strategy-contracts_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_steth_stuck` (control, original code) | PASS: redeem reverts, 10 stETH stuck on the vault, depositor has 0 ETH |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `withdraw delegatecall should revert`; 0 stETH on the vault. Same steps as the executor: vault ends with 10 ETH and 0 stETH, stETH supply 0 |
| `test_patched_stakeAndPartialWithdraw` (functionality) | PASS: stake still gives 10 stETH; withdrawing 4 returns 4 ETH and leaves 6 stETH; withdrawing 7 reverts with an underflow and changes nothing; only the executor can run strategies |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed strategy. "Go to the fix" stops in the new `withdraw`, where the
vault's stETH is burned instead of the delegatecall failing.

## How to reproduce

```bash
cd 44983-h-03-lack-of-withdrawal-functionality-in-strategy-contracts_exp
forge test -vv
```

`test_exploit_steth_stuck` asserts the revert, a 10 stETH vault balance, and a 0 ETH depositor balance. `test_control_fixed_strategy_returns_eth` asserts the unwrap. Output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44983-h-03-lack-of-withdrawal-functionality-in-strategy-contracts.md
- Report: https://github.com/pashov/audits/blob/master/team/md/Nexus-security-review_2024-11-29.md
