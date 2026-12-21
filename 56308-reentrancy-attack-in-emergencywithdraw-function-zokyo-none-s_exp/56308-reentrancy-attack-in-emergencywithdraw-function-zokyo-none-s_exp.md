# Stargate — `LPStaking.emergencyWithdraw` pays `user.amount` before clearing it

> **Vulnerability classes:** vuln/reentrancy/single-function · vuln/logic/incorrect-order-of-operations · vuln/logic/missing-check
>
> **Reproduction:** Local Foundry reproduction of the pre-fix order. The LP token notifies the recipient. No fork. Trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56308-reentrancy-attack-in-emergencywithdraw-function-zokyo-none-s.md -->
<!-- date: 2021-12 -->

## Root cause

The December 2021 `emergencyWithdraw` transferred `user.amount` and only then wrote `user.amount = 0` and `user.rewardDebt = 0`. The LP token notifies the recipient, so the attacker re-enters while `user.amount` is still the full stake and is paid again. The function also has no emergency-status check, so it is callable in the normal state.

```solidity
uint256 userAmount = user.amount;
// @> VULN:
pool.lpToken.transfer(address(msg.sender), userAmount);
user.amount = 0;
user.rewardDebt = 0;
```

A victim has 1000 LP staked. The attacker stakes 100 LP, calls `emergencyWithdraw`, and the callback calls it again. The attacker receives 200 LP. The extra 100 LP comes out of the victim's stake. The staking contract is left holding 900 LP against the victim's recorded 1000.

## Attack path

```mermaid
flowchart TD
    A["Victim stakes 1000 LP"] --> B["Attacker stakes 100 LP"]
    B --> C["emergencyWithdraw reads amount 100"]
    C --> D["LP transfer notifies the attacker"]
    D --> E["Re-entered emergencyWithdraw pays 100 again"]
    E --> F["amount is zeroed only after both payments"]
    F --> G["Attacker keeps 100 LP taken from the victim"]
```

## PoC

The fixed staking writes `user.amount = 0` before the transfer. The same callback then transfers 0. The attacker is left with their own 100 LP and the victim's 1000 LP stays in the contract.

```bash
cd 56308-reentrancy-attack-in-emergencywithdraw-function-zokyo-none-s_exp
forge test -vv
```

## Remediation

Copy `user.amount` to a local, set `user.amount` and `rewardDebt` to 0, then transfer the local amount. Gate the function on an emergency flag if it should not be a normal exit.

## Fix

**Clear the stake before `emergencyWithdraw` transfers the LP.** `emergencyWithdraw` still snapshots `user.amount` into `userAmount`, then writes `user.amount = 0` and `user.rewardDebt = 0`, and only then calls `pool.lpToken.transfer` with the cached amount. Storage layout and the external interface are unchanged. `deposit` is unchanged. The PoC's `LPStakingFixed` control contract is unchanged.

```diff
-    /// Pre-fix emergencyWithdraw: transfer, then zero. No emergency-status check.
+    /// Fixed emergencyWithdraw: zero the stake, then transfer the cached amount.
     function emergencyWithdraw(uint256 _pid) public {
         PoolInfo storage pool = poolInfo[_pid];
         UserInfo storage user = userInfo[_pid][msg.sender];
         uint256 userAmount = user.amount;
         lastUserAmount = userAmount;
-        // @> VULN:
-        pool.lpToken.transfer(address(msg.sender), userAmount);
+        // FIX: clear amount and rewardDebt before the LP callback can re-enter
         user.amount = 0;
         user.rewardDebt = 0;
+        pool.lpToken.transfer(address(msg.sender), userAmount);
         emergencyCalls += 1;
     }
```

**Why it stops the exploit.** The attacker still stakes 100 LP and `emergencyWithdraw` still snapshots 100. The stake is cleared before the LP token notifies the recipient, so the callback's second `emergencyWithdraw` reads `user.amount == 0` and transfers 0. `run()` then hits `require(received == ATTACK_STAKE * 2, "double withdraw")` with `received == 100` and reverts. Replaying the same deposits against a fresh patched `LPStaking` leaves the attacker with 100 LP and the staking contract with the victim's 1000 LP.

**Provenance.** This is the fix Stargate shipped in [`LPStaking.emergencyWithdraw`](https://github.com/stargate-protocol/stargate/blob/main/contracts/LPStaking.sol): cache `userAmount`, set `user.amount` and `user.rewardDebt` to 0, then `safeTransfer`. Zokyo's [recommendation](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2021-12-31-Stargate.md) asked for that CEI order and also for an emergency-status gate. The shipped function is still callable without an emergency flag, so this patch applies only the CEI reorder.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56308-reentrancy-attack-in-emergencywithdraw-function-zokyo-none-s.sol](patch/src/test/56308-reentrancy-attack-in-emergencywithdraw-function-zokyo-none-s.sol); [test/56308-reentrancy-attack-in-emergencywithdraw-function-zokyo-none-s_patch.sol](test/56308-reentrancy-attack-in-emergencywithdraw-function-zokyo-none-s_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reenters_emergency_withdraw` (control, original code) | PASS: attacker paid 200 LP, stolen 100 LP, staking left with 900 LP |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `double withdraw`; replay leaves attacker with 100 LP and staking with the victim's 1000 LP |
| `test_patched_honestEmergencyWithdrawPaysOnce` (honest exit) | PASS: deposit 250 LP, `emergencyWithdraw` returns 250 LP, `user.amount` and `rewardDebt` are 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed staking. "Go to the fix" stops on the stores that clear `user.amount` and `rewardDebt` before the LP transfer.

## References

- AuditVault finding 56308
- Report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2021-12-31-Stargate.md
