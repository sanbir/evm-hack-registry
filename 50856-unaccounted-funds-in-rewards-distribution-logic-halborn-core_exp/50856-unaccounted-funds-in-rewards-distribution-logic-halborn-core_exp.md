# A failed reward send still consumes the remainder

> **Vulnerability classes:** vuln/logic/failed-transfer · vuln/defi/reward-accounting

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/50856-unaccounted-funds-in-rewards-distribution-logic-halborn-core.md -->
<!-- date: 1970-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 of rewards stays in the contract. remain is already 0, so the failed share is not forwarded |
| **Vulnerable contract** | `Rewards.receiveRewards` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` with value 100 |
| **Chain / block / date** | Ethereum model · block 0 · 1970-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `remain` is reduced before `send`, and a failed send does not restore it |

```mermaid
flowchart TD
    A["receiveRewards is called with 100"] --> B["remain is reduced by the member's share before the send"]
    B --> C["The member rejects the ETH"]
    C --> D["VULN remain is 0 and the contract still holds 100"]
    B --> E["Control restores remain when the send fails"]
    E --> F["The 100 is forwarded to the foundation"]
```

## TL;DR

`receiveRewards` computes each whitelist share, subtracts it from `remain`, and then `send`s it. The quoted code subtracts first. A member that rejects ETH leaves the coins in the contract, and `remain` no longer includes them, so the later forward of `remain` does not move them.

A call with 100 and one member who rejects it ends with `remain` 0 and 100 still in the contract. The control restores `remain` on failure and forwards that 100 to the foundation. The contract is left empty.

The finding has no month, so the date marker is 1970-01.

## The vulnerable code

```solidity
remain -= share;
(bool ok,) = member.call{value: share}("");
failed = !ok;
stuck = address(this).balance; // @> VULN: the failed share was already removed from remain
```

## Impact

The member's 100 is neither delivered nor left in `remain`. It sits in the contract outside the distribution that was supposed to assign it.

## Fix

**Reduce remain only after a successful whitelist send.** `receiveRewards` now subtracts the member share from `remain` only when the send succeeds. Storage layout and the external interface are unchanged. This is the fix CoreDAO shipped ([commit 340eca9](https://github.com/coredao-org/core-genesis-contract/commit/340eca9db07a93024501b5fe116bacada8ba0220)): in `SystemReward.receiveRewards`, `remain -= toWhiteListValue` moved from before `send()` into the success branch.

```diff
         uint256 share = value;
-        remain -= share;
         deducted = remain;
         (bool ok,) = member.call{value: share}("");
+        if (ok) {
+            remain -= share; // FIX: remain is reduced only after a successful send
+        }
         failed = !ok;
         delivered = ok ? share : 0;
-        stuck = address(this).balance; // @> VULN: the failed share was already removed from remain, so it is no longer assigned
+        stuck = address(this).balance;
```

**Why it stops the exploit.** The run sends 100 to a member that rejects ETH. On the original code `remain` is already 0, so the 100 stays in the contract unaccounted and `run()` marks 100 STUCK-REWARD. With the fix the failed send leaves `remain` at 100. `run()` then hits `require(remain == 0, "remain already spent")`, reverts, and the marker stays at 0. A member that accepts ETH is still paid 100 and `remain` goes to 0.

**Provenance.** Halborn recommended adjusting `remain` only after a successful transfer. CoreDAO shipped that reorder in commit 340eca9. The same commit also adds a whitelist decode length check, which is unrelated and is not part of this patch. The PoC model has no foundation forward; the patch only applies the `remain` reorder to `Rewards`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/50856-unaccounted-funds-in-rewards-distribution-logic-halborn-core.sol](patch/src/test/50856-unaccounted-funds-in-rewards-distribution-logic-halborn-core.sol); [test/50856-unaccounted-funds-in-rewards-distribution-logic-halborn-core_patch.sol](test/50856-unaccounted-funds-in-rewards-distribution-logic-halborn-core_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_failed_send_leaves_100_unaccounted` (control, original code) | PASS: remain 0, contract still holds 100, 100 STUCK-REWARD marked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `remain already spent`; remain 100, balance 100, delivered 0 |
| `test_patched_successfulSendStillPaysMember` (functionality) | PASS: accepting member receives 100, remain 0, contract empty |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed `Rewards`. "Go to the fix" stops on the `if (ok)` check that now skips the `remain` subtraction after the failed send.

## How to reproduce

```bash
cd 50856-unaccounted-funds-in-rewards-distribution-logic-halborn-core_exp
forge test -vv
```

`test_exploit_failed_send_leaves_100_unaccounted` asserts remain 0 and a balance of 100. `test_control_failed_send_forwards_the_remainder` asserts the foundation receives 100 and the contract is empty.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/50856-unaccounted-funds-in-rewards-distribution-logic-halborn-core.md
- Halborn report: CoreDAO BTC hardfork enhancement
