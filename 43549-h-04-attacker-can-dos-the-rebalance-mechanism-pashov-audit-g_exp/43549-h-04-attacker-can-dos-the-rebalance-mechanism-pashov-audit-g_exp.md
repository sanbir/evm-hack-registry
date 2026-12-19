# Bunni: a 1 wei donation makes rebalanceOrderPreHook revert

> **Vulnerability classes:** `vuln/dos/frozen-funds` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/43549-h-04-attacker-can-dos-the-rebalance-mechanism-pashov-audit-g.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The 1000-token rebalance order cannot execute. `rebalanced` stays false |
| **Vulnerable contract** | `BunniHook.rebalanceOrderPreHook` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Absolute balance check instead of a balance delta |

## TL;DR

The August review's prehook requires `currency.balanceOfSelf() == args.amount`. Donating 1 wei first makes the balance `amount + 1` after the order pull. The hook reverts with `BunniHook__PrehookPostConditionFailed`. A pull of exactly `amount` onto an empty hook succeeds.

## The vulnerable code

```solidity
if (currency.balanceOfSelf() != amount) { // @> VULN: the whole balance must equal the order amount, so a 1 wei donation makes the check fail
    revert BunniHook__PrehookPostConditionFailed();
}
```

The review says to compare the increase in balance with `args.amount`, not the total balance. `balanceOfSelf` is the v4 Currency helper, inlined into the hook.

## Root cause

The hook can already hold manager fees when am-AMM is on, and anyone can transfer the order token to the hook. Either residue breaks an equality check against the order size.

## Preconditions

- The order amount is 1000 tokens.
- The hook's token balance is 1 wei before the pull.
- The prehook pulls `amount` and then compares the whole balance.

## Attack walkthrough

1. Donate 1 wei to the hook.
2. Call the prehook with amount 1000 tokens.
3. The pull would make the balance 1000 tokens plus 1 wei.
4. The equality reverts. `rebalanced` is false.
5. The control, with an empty hook, sets `rebalanced` and holds exactly 1000 tokens.

## Diagrams

```mermaid
flowchart TD
    A["Hook is donated 1 wei"] --> B["Order pulls 1000 tokens"]
    B --> C["VULN balance is not equal to amount"]
    C --> D["Prehook reverts"]
    D --> E["rebalanced stays false"]
    F["Empty hook pulls exactly 1000"] --> G["Control rebalance succeeds"]
```

## Impact

Autonomous rebalancing does not run. The order cannot be filled while any unexpected token balance sits on the hook. One wei is enough. The same revert happens when am-AMM manager fees are already on the hook.

## Remediation

Measure the balance before the pull and require that the increase equals `args.amount`. Do not require the total balance to equal `args.amount`.

## Fix

**Check the balance increase across the pull, not the total balance.** `rebalanceOrderPreHook` caches `currency.balanceOfSelf()` before `transferFrom` and requires the increase to be at least the order amount. Storage layout and the external interface are unchanged. This is the check Bunni shipped ([PR #98](https://github.com/Bunniapp/bunni-v2/pull/98), [commit ee9a265](https://github.com/Bunniapp/bunni-v2/commit/ee9a2650e8206ce6309f6b685c91ade968483f95)).

```diff
     function rebalanceOrderPreHook(uint256 amount) external {
+        uint256 inputBalanceBefore = currency.balanceOfSelf(); // FIX: cache the balance before the pull
         currency.transferFrom(msg.sender, address(this), amount); // STORY: pull
-        if (currency.balanceOfSelf() != amount) { // @> VULN: the whole balance must equal the order amount, so a 1 wei donation makes the check fail
+        if (currency.balanceOfSelf() - inputBalanceBefore < amount) { // FIX: require the increase, not the total, is at least the order amount
             revert BunniHook__PrehookPostConditionFailed();
         }
         rebalanced = true;
```

**Why it stops the exploit.** The attack donates 1 wei, then the prehook pulls 1000e18. The old check required the whole balance to equal 1000e18, so 1000e18 + 1 reverted and `rebalanced` stayed false. With the fix the hook records the 1 wei first; the increase is 1000e18, the check passes, and `rebalanced` is set. The same `Exploit.run()` then fails its own `require(dos, "rebalanced")` and the run reverts with `rebalanced`. After that revert the hook is empty again. Replaying the donation against the patched hook, the prehook succeeds and the hook holds 1000e18 + 1.

**Provenance.** Pashov H-04 recommended requiring that the balance increase equals `args.amount`. The August 2024 fixes-review commits still had `balanceOfSelf() != args.amount`. Bunni later shipped the delta check in commit ee9a265: cache the input balance, then require `balanceOfSelf() - inputBalanceBefore >= args.amount`. The patch adopts that shipped at-least check rather than the report's equality. An honest empty-hook pull of exactly 1000e18 still succeeds.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/43549-h-04-attacker-can-dos-the-rebalance-mechanism-pashov-audit-g.sol](patch/src/test/43549-h-04-attacker-can-dos-the-rebalance-mechanism-pashov-audit-g.sol); [test/43549-h-04-attacker-can-dos-the-rebalance-mechanism-pashov-audit-g_patch.sol](test/43549-h-04-attacker-can-dos-the-rebalance-mechanism-pashov-audit-g_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_donation_bricks_rebalance` (control, original code) | PASS: 1 wei donation, prehook reverts, `rebalanced` stays false, hook holds 1 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `rebalanced`; after the revert a 1 wei donation plus a 1000e18 pull sets `rebalanced` and the hook holds 1000e18 + 1 |
| `test_patched_rebalanceStillWorks` (hook still works) | PASS: empty hook pull of 1000e18 succeeds; leftover 123 wei still rebalances and the hook holds 1000e18 + 123 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed hook. "Go to the fix" stops on the delta check that now lets the leftover wei through.

## How to reproduce

```bash
cd 43549-h-04-attacker-can-dos-the-rebalance-mechanism-pashov-audit-g_exp
forge test -vv
```

Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/43549-h-04-attacker-can-dos-the-rebalance-mechanism-pashov-audit-g.md
- Pashov Bunni August review: https://github.com/pashov/audits/blob/master/team/md/Bunni-security-review-August.md
- Repo: https://github.com/timeless-fi/bunni-v2
- The finding file has no genome frontmatter. The report rates Impact Medium and Likelihood High. AuditVault records impact HIGH.

