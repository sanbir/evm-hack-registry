# BunniHook rebalance sends managers' bids to the attacker's pool

> **Vulnerability classes:** `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/43544-c-05-attacker-can-steal-bids-and-rent-tokens-from-bunnihook.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 BT1 of bids and rents |
| **Vulnerable contract** | `BunniHook.rebalanceOrderPostHook` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Post-hook forwards the whole balance |

## TL;DR

BunniHook holds 1000 BT1 that managers posted as am-AMM bids. `rebalanceOrderPostHook` treats `balanceOf(this)` as the amount just bought and transfers all of it to the hub of the pool being rebalanced. The attacker points that hub at themselves and receives the 1000 BT1. `rebalanceReceived`, which forwards only the amount the swap actually delivered, leaves the 1000 BT1 on the hook when that amount is 0.

## Background

Pashov Audit Group's Bunni v2 review, published 5 November 2024, finding C-05. The report shows `orderOutputAmount = args.currency.balanceOfSelf()` inside `rebalanceOrderPostHook`, and describes an attacker pool whose output currency is the victim BunniToken.

## The vulnerable code

```solidity
orderOutputAmount = token.balanceOf(address(this)); // @> VULN: full balance, not the amount this swap just received
// FIX: orderOutputAmount = balanceAfter - balanceBefore
```

The change that removes the harm:

```diff
- orderOutputAmount = token.balanceOf(address(this));
+ orderOutputAmount = balanceAfter - balanceBefore;
```

## Root cause

The hook does not snapshot its balance before the swap. Every token already held, including bids and rents, is indistinguishable from swap output and is pushed to the hub.

## Preconditions

- The hook's BT1 balance is 1000 ether of bids.
- The attacker can cause a rebalance whose output currency is that same BT1.
- The hub argument is the attacker's address.

## Attack walkthrough

1. The hook's balance is read as 1000 BT1.
2. The post-hook sets the output to that balance.
3. The hook transfers 1000 BT1 to the attacker.
4. The hook balance is 0.
5. The control forwards a received amount of 0 and the bids stay.

## Diagrams

```mermaid
flowchart TD
    A["Hook holds 1000 BT1 of bids"] --> B["Attacker rebalance uses BT1 as the output"]
    B --> C["VULN output amount is balanceOf the hook"]
    C --> D["1000 BT1 is transferred to the attacker"]
    B --> E["Control forwards only the received amount and bids stay"]
```

## Impact

Managers lose 1000 BT1. The attacker holds it. The control path does not move the bids.

## Remediation

Transfer only the tokens received during this rebalance, which is the balance increase, not `balanceOf` of the hook.

## Fix

**Forward only the rebalance balance increase, not the hook's whole token balance.** `rebalanceOrderPreHook` snapshots the output-currency balance, and `rebalanceOrderPostHook` forwards `balanceAfter - balanceBefore`. Tokens already on the hook are excluded. The original `swept` slot and the post-hook selector stay the same. This is the fix Bunni shipped ([commit 44e1192](https://github.com/Bunniapp/bunni-v2/commit/44e11921653c8d7b09bffc4406b835f93720e14f), [PR #44](https://github.com/Bunniapp/bunni-v2/pull/44)).

```diff
     uint256 public swept;
+    uint256 public outputBalanceBefore;
+    bool public outputBalanceSnapshotted;
+
+    function rebalanceOrderPreHook(address currency) external {
+        outputBalanceBefore = BunniToken(currency).balanceOf(address(this));
+        outputBalanceSnapshotted = true;
+    }
+
     function rebalanceOrderPostHook(address currency, address hub) external returns (uint256 orderOutputAmount) {
         BunniToken token = BunniToken(currency);
-        orderOutputAmount = token.balanceOf(address(this)); // @> VULN: full balance, not the amount this swap just received
-        // FIX: orderOutputAmount = balanceAfter - balanceBefore
+        uint256 balanceBefore = outputBalanceSnapshotted
+            ? outputBalanceBefore
+            : token.balanceOf(address(this));
+        orderOutputAmount = token.balanceOf(address(this)) - balanceBefore; // FIX: forward only the balance increase
         token.transfer(hub, orderOutputAmount);
         swept = orderOutputAmount;
+        outputBalanceSnapshotted = false;
     }
```

**Why it stops the exploit.** The attack calls `rebalanceOrderPostHook` while the hook already holds 1000 BT1 and no swap has delivered new BT1. The patched post-hook takes that 1000 as `balanceBefore`, computes a delta of 0, and transfers 0. `run()` then hits `require(stolen == 1000 ether, "swept")` and reverts. The hook still holds 1000 BT1 and the attacker holds 0.

**Provenance.** Pashov recommended transferring only the amounts received from the rebalance swap. Bunni implemented that in commit 44e1192: the pre-hook stores `outputBalanceBefore`, and the post-hook subtracts it from `balanceOfSelf()`. The protocol kept the snapshot in transient storage; this reduction uses ordinary storage. The attack path never calls a pre-hook, so a post-hook with no snapshot treats the current balance as the baseline and forwards 0.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/43544-c-05-attacker-can-steal-bids-and-rent-tokens-from-bunnihook.sol](patch/src/test/43544-c-05-attacker-can-steal-bids-and-rent-tokens-from-bunnihook.sol); [test/43544-c-05-attacker-can-steal-bids-and-rent-tokens-from-bunnihook_patch.sol](test/43544-c-05-attacker-can-steal-bids-and-rent-tokens-from-bunnihook_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_sweeps_bids` (control, original code) | PASS: post-hook returns 1000 BT1, hook balance 0, attacker holds 1000 BT1 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `swept`; hook keeps 1000 BT1, attacker holds 0 |
| `test_patched_rebalanceForwardsOnlyReceivedAmount` (honest rebalance) | PASS: after a snapshot, 50 BT1 received are forwarded and the 1000 BT1 of bids stay |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed hook. "Go to the fix" stops on the line that sets `orderOutputAmount` to the balance increase.

## How to reproduce

```bash
cd 43544-c-05-attacker-can-steal-bids-and-rent-tokens-from-bunnihook_exp
forge test -vv
```

`test_exploit` is the harm. The control test is the guarded path. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/43544-c-05-attacker-can-steal-bids-and-rent-tokens-from-bunnihook.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Bunni-security-review-August.md
