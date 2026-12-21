# Sapien staking: unstake pays the recorded balance without deducting it

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62035-missing-balance-deduction-in-unstaking-functions-allows-cont.md -->
<!-- date: 2025-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A 100 SAPIEN stake is withdrawn four times. The attacker holds 400. The pool falls from 1,000 to 600 |
| **Vulnerable contract** | `SapienStaking.unstake` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Staking position is paid out and left active |

## TL;DR

unstake reads StakingInfo.amount, transfers that amount, and does not set the amount to zero or clear isActive. The same orderId can be withdrawn for as long as the contract holds tokens. One 100 SAPIEN stake, against 900 SAPIEN already deposited by other users, is withdrawn four times. The attacker finishes with 400. The other depositors are left with 600. The control zeroes the position, so the second unstake pays nothing and the 900 stays put.

## Background

Quantstamp's June 2025 Sapien review. initiateUnstake and unstake never deduct the staked amount, and the lock duration is not checked on the way out. The client later deducted the balance and cleared the active flag. This reduction keeps the missing deduction. There is no cooldown in the model, matching the report's note that the lock is not enforced. The other 900 SAPIEN is already in the contract when the attack starts.

## The vulnerable code

```solidity
require(info.isActive, "inactive");
uint256 amount = info.amount;
require(amount > 0, "zero");
// @> VULN: staked balance is not deducted and isActive stays true
token.transfer(msg.sender, amount);
```

## Root cause

The transfer uses the stored amount as the payout and then leaves that storage alone. The next call sees the same active position and pays it again.

## Preconditions

- The staking contract already holds 900 SAPIEN from other depositors.
- The attacker can open one 100 SAPIEN position.
- unstake does not reduce StakingInfo.amount and does not clear isActive.

## Attack walkthrough

1. The attacker stakes 100. The pool holds 1,000.
2. unstake pays 100 and leaves the position at 100 active.
3. The same order is unstaked three more times. The attacker holds 400.
4. The pool holds 600. The recorded stake is still 100 and still active.
5. On the control, the first unstake zeroes the position. The second call reverts. The other 900 is untouched.

## Diagrams

```mermaid
flowchart TD
    A["Stake 100 against 900 already in the pool"] --> B["Pool balance is 1000"]
    B --> C["unstake reads amount 100 and isActive"]
    C --> D["VULN transfers 100 and does not deduct the position"]
    D --> E["Three more unstakes pay 300 more"]
    E --> F["Attacker holds 400 and the pool holds 600"]
    B --> G["Control sets amount to 0 and clears isActive"]
    G --> H["Second unstake pays 0 and the other 900 stays"]
```

## Impact

The attacker deposited 100 SAPIEN and withdrew 400 SAPIEN. The 300 SAPIEN difference is taken from the 900 SAPIEN other depositors had in the contract. Those tokens are no longer fully backed. The staking record still says the attacker has an active 100 SAPIEN position, so another unstake would pay again. The control pays the 100 once and leaves the 900 in the contract.

## Remediation

Set the stored amount to zero and isActive to false before the transfer. After that change the second unstake does not pay.

## Fix

**Deduct the staked amount and close the position on unstake.** `unstake` now subtracts the paid amount from `StakingInfo.amount` and sets `isActive` from the remaining balance. Storage layout and the external interface stay the same. This is the state update Sapien shipped ([commit f647099](https://github.com/Sapien-io/sapien-contracts/commit/f647099b7988fa4d01fac6a9f3481d25e748527a)).

```diff
         require(info.isActive, "inactive");
         uint256 amount = info.amount;
         require(amount > 0, "zero");
-        // @> VULN: staked balance is not deducted and isActive stays true
+        info.amount -= amount;
+        info.isActive = info.amount > 0;
         token.transfer(msg.sender, amount);
```

**Why it stops the exploit.** The attack stakes 100, then calls `unstake` four times on the same `orderId`. After the first payout the patched position holds 0 and `isActive` is false, so the second `unstake` reverts `inactive`. Because `run()` is one transaction, that revert unwinds the stake and the first payout: the attacker still holds 100 SAPIEN and the pool still holds the other depositors' 900. An honest unstake still pays the recorded 100 once.

**Provenance.** Quantstamp SAP-1 recommended updating the staking position on unstake. The client first deducted the balance in [4a45a4a](https://github.com/Sapien-io/sapien-contracts/commit/4a45a4a7cf52ee0421ad6a4683fe7e57c1af3b04), then shipped `info.amount -= amount; info.isActive = info.amount > 0` in f647099. This reduction unstakes the full recorded amount in one call, so those two writes close the position. The same commit also added lock-period and amount checks that this model does not include. The shipped `unstake` wrote state after the transfer; the patch writes it first.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/62035-missing-balance-deduction-in-unstaking-functions-allows-cont.sol](patch/src/test/62035-missing-balance-deduction-in-unstaking-functions-allows-cont.sol); [test/62035-missing-balance-deduction-in-unstaking-functions-allows-cont_patch.sol](test/62035-missing-balance-deduction-in-unstaking-functions-allows-cont_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unstake_repeats` (control, original code) | PASS: attacker holds 400 SAPIEN, the position stays 100 and active, the pool is left with 600 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `inactive`; attacker still holds 100, the pool still holds 900 |
| `test_patched_stakeAndUnstakeOnce` (honest stake and unstake) | PASS: 100 paid once, position closed, second unstake reverts `inactive`, other 900 intact |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed staking contract. "Go to the fix" stops on the second `unstake`, where `require(info.isActive)` reverts `inactive`.

## How to reproduce

```bash
cd 62035-missing-balance-deduction-in-unstaking-functions-allows-cont_exp
forge test -vv
```

test_exploit_unstake_repeats asserts a 400 balance, a live 100 position, and 600 left in the pool. test_control_unstakes_once asserts a single 100 payout and a revert on the second call. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62035-missing-balance-deduction-in-unstaking-functions-allows-cont.md
- Quantstamp Sapien report, June 2025: https://certificate.quantstamp.com/full/sapien/ffb7e698-6178-46f0-8df8-52e537af70c0/index.html
