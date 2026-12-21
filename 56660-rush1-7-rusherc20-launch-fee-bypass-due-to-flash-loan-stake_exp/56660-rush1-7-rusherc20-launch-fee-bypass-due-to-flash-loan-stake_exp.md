# A same-transaction staker withdraws the Rush launch fee

> **Vulnerability classes:** vuln/defi/donation-attack · vuln/logic/share-price

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56660-rush1-7-rusherc20-launch-fee-bypass-due-to-flash-loan-stake.md -->
<!-- date: 2025-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A staker with 99 of 100 shares keeps 89.1 of the 90 pool fee |
| **Vulnerable contract** | `LiquidityDeployer.deployLiquidity` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | The pool fee is transferred into a vault that prices shares off its token balance |

```mermaid
flowchart TD
    A["An honest staker holds 1 and the attacker deposits 99"] --> B["deployLiquidity splits a 100 fee into 10 reserve and 90 pool fee"]
    B --> C["VULN the 90 is transferred into the vault balance"]
    C --> D["99 of 100 shares withdraw 188.1 and the attacker keeps 89.1"]
    C --> E["Control prices the withdrawal off accounted deposits"]
    E --> F["The attacker receives 99 and the 90 fee stays in the vault"]
```

## TL;DR

`deployLiquidity` computes a fee and transfers `totalFee - reserveFee` straight to the liquidity pool. The finding states the default split is 90 percent to the pool and 10 percent to the reserve. The pool is an ERC4626 that treats its token balance as assets, and deposits and withdrawals are open in the same transaction.

The model uses a 100 fee, so 10 goes to the pair and 90 goes to the pool. An honest staker holds 1 and the attacker holds 99. After the transfer the pool balance is 190. The 99 shares withdraw 188.1, and 89.1 of the fee is sent to the attacker. The control prices shares off deposits that the vault itself recorded. That withdrawal returns 99, and the pool still holds the honest 1 plus the 90 fee.

## The vulnerable code

```solidity
reserveFeeStored = reserveFee;
weth.transfer(address(pair), reserveFee);
poolFeeStored = poolFee;
weth.transfer(address(pool), poolFee); // @> VULN: the vault prices shares off this balance
```

## Impact

The launch fee that was meant to stay in the pool as yield is withdrawn by the dominant staker in the same transaction. Here that amount is 89.1 of the 90 pool fee.

## Fix

**Refuse a LiquidityPool withdraw in the same block as the deposit.** `deposit` records `lastDepositBlock[msg.sender]`, and `withdraw` requires a later block. The mapping is appended after the existing state; the original variables, the `deployLiquidity` transfer, and the external interface stay as they were.

```diff
     bool public pricesFromBalance;
+    mapping(address => uint256) public lastDepositBlock;
 ...
         accounted += amt;
+        lastDepositBlock[msg.sender] = block.number;
         lastAssets = weth.balanceOf(address(this));
 ...
     function withdraw(uint256 shareAmt) external returns (uint256 assets) {
+        require(block.number > lastDepositBlock[msg.sender], "same block");
         uint256 supply = totalShares;
```

**Why it stops the exploit.** The attack deposits 99, launches so the 90 fee lands in the pool, and withdraws in the same call. On the patched pool that withdraw hits `require(block.number > lastDepositBlock[msg.sender])` and reverts with `same block`. `run()` rolls back and the attacker keeps 0 of the fee. Replaying the same steps against a live patched pool, the withdraw reverts and the pool still holds the 100 of deposits plus the 90 fee (190). A staker who deposited in an earlier block can still withdraw.

**Provenance.** Hexens recommended this for [RUSH1-7](https://hexens.io/audit-reports/rush-trading-token-deployment-liquidity-bootstrapping-jan-2025): "Flash loan staking should be protected against by not allowing users to deposit and withdraw in the same block." Rush acknowledged the finding and did not ship a code change. `LiquidityPool.sol` is the same at the audited commit `60504a66` and at the report's fix commit `2ba660b1`, and current `main` still has no same-block lock; the client relied on RushRouterAlpha signatures. The patch applies the recommendation to this PoC's pool.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56660-rush1-7-rusherc20-launch-fee-bypass-due-to-flash-loan-stake.sol](patch/src/test/56660-rush1-7-rusherc20-launch-fee-bypass-due-to-flash-loan-stake.sol); [test/56660-rush1-7-rusherc20-launch-fee-bypass-due-to-flash-loan-stake_patch.sol](test/56660-rush1-7-rusherc20-launch-fee-bypass-due-to-flash-loan-stake_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_staker_takes_89_1_of_the_fee` (control, original code) | PASS: attacker receives 89.1, withdrawal is 188.1 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `same block`; pool keeps 190, attacker keeps 0 of the fee |
| `test_patched_depositThenNextBlockWithdrawWorks` (functionality) | PASS: next-block withdraw returns the 50 stake; launch still sends 10 to the pair and 90 to the pool |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed pool. "Go to the fix" stops on the `withdraw` check that now reverts with `same block`.

## How to reproduce

```bash
cd 56660-rush1-7-rusherc20-launch-fee-bypass-due-to-flash-loan-stake_exp
forge test -vv
```

`test_exploit_staker_takes_89_1_of_the_fee` asserts the attacker receives 89.1 and the withdrawal is 188.1. `test_control_accounted_assets_keep_the_fee` asserts the withdrawal is 99 and the pool keeps 91.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/56660-rush1-7-rusherc20-launch-fee-bypass-due-to-flash-loan-stake.md
- Hexens report: Rush Trading, 2025-02-03
