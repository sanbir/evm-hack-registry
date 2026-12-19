# A removed operator still claims 1,000 rewards because removal does not touch the balance

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/access-control/broken-logic
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/26461-c-02-operator-can-still-claim-rewards-after-being-removed-fr.md -->
<!-- date: 2023-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The removed operator claims 1,000 rewards. Seizing on removal sends that 1,000 to the pool and the later claim pays 0 |
| **Vulnerable contract** | `PoolGovernance26461.deleteOperators` (reduction of Smoothly `PoolGovernance`) |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2023-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `deleteOperators` clears `isOperator` and leaves `operatorRewards` unchanged |

## TL;DR

The operator has 1,000 unclaimed rewards. Governance removes them. `isOperator` becomes false and `operatorRewards` is still 1,000. `claim` transfers the 1,000. The control removal zeroes the balance, sends the 1,000 to the pool, and the same claim pays 0.

## Background

Pashov, Smoothly, C-02, 1 August 2023. `deleteOperators` is the path used when an operator is slashed or has gone inactive. It removes the account from `PoolGovernance` and does not move `operatorRewards`. A malicious operator who was removed can still claim. An inactive operator's balance stays in the contract with no one to sweep it. The report's fix is to transfer the rewards to a chosen account, for example `SmoothlyPool`, as part of removal.

## The vulnerable code

```solidity
function deleteOperators(address op) external {
    // @> VULN: the operator is removed from governance but operatorRewards[op] is left intact, so the removed operator can still claim.
    isOperator[op] = false;
}
```

`claim` then pays `operatorRewards[op]` and zeroes it. Removal never reaches that mapping.

## Root cause

The operator flag and the reward balance are separate, and only the flag is updated. Claim does not check `isOperator`. Whoever is still in the mapping gets paid.

## Preconditions

- The operator has a non-zero `operatorRewards` balance. Here it is 1,000, and the governance contract holds the tokens.
- Governance calls `deleteOperators`. That is the intended slash path, not a malicious admin. The harm is the removed operator calling `claim` afterwards.

## Attack walkthrough

1. Accrued rewards are 1,000 ([output.txt:9](output.txt)).
2. After removal the balance on the books is still 1,000 ([output.txt:11](output.txt)).
3. The removed operator claims 1,000 ([output.txt:13](output.txt)).
4. Control seizes 1,000 to the pool ([output.txt:15](output.txt)). The later claim pays 0 ([output.txt:17](output.txt)).
5. `[PASS]` ([output.txt:6](output.txt)).

## Diagrams

```mermaid
flowchart TD
    accrue["Operator has 1000 unclaimed rewards"] --> remove["deleteOperators clears only the operator flag"]
    remove --> still["operatorRewards is still 1000"]
    still --> claim["The removed operator claims 1000"]
    claim --> ctrl["Control sends the 1000 to the pool and the claim pays 0"]
```

## Impact

Rewards that were supposed to be slashed are paid to the removed operator. The pool is short 1,000. On the control path the pool receives the 1,000 and the operator receives 0.

## Remediation

On removal, read `operatorRewards[op]`, set it to zero, and transfer that amount to the pool before the operator can claim.

## Fix

**Send a removed operator's rewards to the pool.** `deleteOperators` reads `operatorRewards[op]`, sets that slot to 0, and transfers the amount in reward tokens to the pool. `deleteOperators(address)` keeps its signature, `claim` is unchanged, and the new pool address is a constant, so no storage slot is added.

```diff
     mapping(address => uint256) public operatorRewards;
+    // This reduction's Smoothly pool, the same address as Exploit.POOL.
+    // The real contract assigns `pool = new SmoothlyPool()` in the constructor.
+    address internal constant SMOOTHLY_POOL = 0x9999999999999999999999999999999999999999;

     function deleteOperators(address op) external {
-        // @> VULN: the operator is removed from governance but operatorRewards[op] is left intact, so the removed operator can still claim.
         isOperator[op] = false;
+        // FIX: transfer the unclaimed balance to the pool, then clear it. claim pays operatorRewards.
+        uint256 seized = operatorRewards[op];
+        operatorRewards[op] = 0;
+        if (seized > 0) {
+            rewards.transfer(SMOOTHLY_POOL, seized);
+        }
     }
```

**Why it stops the exploit.** The run assigns 1000 ether, removes the operator, and then requires `rewardsLeftOnBooks == 1000 ether`. Removal now leaves 0 and sends the 1000 ether to the pool, so `claim` pays 0 and `require(..., "left")` reverts. The patched replay reverts with profit 0. The same removal, run without that require, leaves the operator's token balance at 0 and the pool's at 1000 ether (`1000000000000000000000`).

**Provenance.** This is the fix Smoothly shipped in [commit c2c445d](https://github.com/Smoothly-Protocol/contracts/commit/c2c445d905ae26f8eba0c1dbae963fd1a7ec4048) (message says H-01; the diff is the C-02 change in `deleteOperators`). That commit sends the ETH balance to `address(pool)` and zeroes `operatorRewards`. Here the rewards are the ERC20 `Cash26461`, so the transfer is `rewards.transfer`. The real `pool` is an immutable `SmoothlyPool` deployed in the constructor; this file has no such contract, so `SMOOTHLY_POOL` is `0x9999999999999999999999999999999999999999`, the address `Exploit` already calls `POOL` and passes to `deleteOperatorsAndSeize`. That is the model's pool, not a caller filter. The commit indexes `_operators[x]` (the scan index) rather than the operator being deleted; this function takes one `address op`, so it clears `operatorRewards[op]`. On the real contract `withdrawRewards` was already `onlyOperator`, so a removed operator could not call it; this reduction's `claim` does not check `isOperator`, which is why the PoC's claim pays, and the patch does not add that check.

**Verified with Foundry.** The patched copy is [patch/src/test/26461-c-02-operator-can-still-claim-rewards-after-being-removed-fr.sol](patch/src/test/26461-c-02-operator-can-still-claim-rewards-after-being-removed-fr.sol). [test/26461-c-02-operator-can-still-claim-rewards-after-being-removed-fr_patch.sol](test/26461-c-02-operator-can-still-claim-rewards-after-being-removed-fr_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_claim_after_removal` (control, original code) | PASS: accrued, still on the books, and claimed are each `1000000000000000000000`; the control seizure to the pool is the same amount and the control claim is 0 |
| `test_patched_exploitBlocked` (same `run()`, patched code) | PASS: `run()` reverts with `left`; the same removal leaves `operatorRewards` at 0, the pool holds `1000000000000000000000`, and `claim` pays 0 |
| `test_patched_activeOperatorStillClaims` (functionality) | PASS: an operator who is still registered is paid `1000000000000000000000`; removing a different operator sends only that amount to the pool; `deleteOperatorsAndSeize` still pays a chosen account `1000000000000000000000` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same `run()` against the fixed `deleteOperators`. "Go to the fix" stops on the transfer of the 1000 ether to the pool.

## How to reproduce

```bash
cd 26461-c-02-operator-can-still-claim-rewards-after-being-removed-fr_exp
forge test -vv
```

## Sources

- AuditVault finding: [26461-c-02-operator-can-still-claim-rewards-after-being-removed-fr](https://github.com/Auditware/AuditVault/blob/main/findings/26461-c-02-operator-can-still-claim-rewards-after-being-removed-fr.md)
- Pashov Audit Group, Smoothly, 1 August 2023: https://github.com/solodit/solodit_content/blob/main/reports/Pashov/2023-08-01-Smoothly.md
