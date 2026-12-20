# Entangle Trillion — Curve/Convex withdrawal selector typo freezes LP exits

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/51369-withdrawals-are-blocked-due-to-wrong-function-name-on-the-cu.md -->
<!-- date: 2024-02 -->

> **Vulnerability classes:** vuln/dependency/unsafe-external-call · vuln/logic/missing-validation · vuln/dos/frozen-funds

> **Reproduction:** Fully local, cheatcode-free synthetic. Run `forge test -vvv` in this folder.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Entangle Trillion |
| Finding | AuditVault 51369 |
| Impact | High |
| Reproduction | Local synthetic; no mainnet fork |
| Vulnerable contract | See `test/51369-withdrawals-are-blocked-due-to-wrong-function-name-on-the-cu.sol` |
| Compiler | Solidity 0.8.24 |

## TL;DR

The CurveCompoundConvexSynthChef integration calls convex.witdraw rather than Convex withdraw. The selector does not exist on the target contract, so a legitimate LP withdrawal reverts and the LP stays in the chef.

## Vulnerable code

The minimized contract preserves the report’s blamed operation with an `@> VULN` marker in [the synthetic](test/51369-withdrawals-are-blocked-due-to-wrong-function-name-on-the-cu.sol).

## Root cause

withdrawLP loads the configured pool then invokes the misspelled interface method. The result cannot be true because the external selector is absent; the chef consequently reverts before it transfers LP to MasterChef.

## Preconditions

The relevant protocol integration is configured and holds the affected asset or retained message. No privileged bypass beyond the intended caller is required for the demonstrated broken path.

## Attack walkthrough

The synthetic gives the chef 100 LP. The master attempts withdrawLP, catches the expected revert, and asserts that all 100 LP remain trapped while the master received none.

## Diagrams

```mermaid
flowchart TD
    A["MasterChef
withdrawLP 100 LP
Chef calls witdraw selector
Convex rejects selector
100 LP remains stuck"] --> B["undefined"]
    B --> C["undefined"]
    C --> D["undefined"]
    D --> E["undefined"]
```

## Impact

The synthetic ends with an on-chain `require` proving the report’s concrete harm, rather than merely proving a function can be called.

## Remediation

Rename the interface member and call to withdraw(uint256,uint256), then regression-test an end-to-end withdrawal against the configured Convex target.

## Fix

**Call Convex withdraw instead of the misspelled witdraw.** The Convex interface member and the `withdrawLP` call are renamed from `witdraw` to `withdraw(uint256,uint256)`. Storage layout and the rest of the chef interface stay the same. The patched Exploit mints the 100 LP onto `RealConvex` rather than the chef, so a successful `withdraw` can return the tokens the way a completed deposit would.

```diff
-interface IConvexWithTypo { function witdraw(uint256 pid, uint256 amount) external returns (bool); }
+interface IConvexWithTypo { function withdraw(uint256 pid, uint256 amount) external returns (bool); }
         Pool memory pool = pools[poolId];
-        bool suc = convex.witdraw(pool.convexID, lpAmount); // @> VULN: Convex exposes withdraw(), not witdraw().
+        bool suc = convex.withdraw(pool.convexID, lpAmount); // FIX: Convex Booster exposes withdraw(), not witdraw().
         chef.addPool(7, 44, lp);
-        lp.mint(address(chef), 100);
+        lp.mint(address(realConvex), 100); // patched setup: Convex holds the LP it must return
```

**Why it stops the exploit.** The original run calls `witdraw`, Convex has no such selector, `withdrawLP` reverts, and the chef keeps 100 LP while MasterChef receives none. After the rename, `convex.withdraw(44, 100)` succeeds, Convex sends 100 LP to the chef, and the chef forwards 100 LP to MasterChef. `run()` then hits `require(withdrawalBlocked, "wrong selector unexpectedly succeeded")` and reverts, so the stuck-LP checks never pass.

**Provenance.** Halborn's recommendation is to correct the Convex interface name to `withdraw(uint256 pid, uint256 amount)`. The [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/51369-withdrawals-are-blocked-due-to-wrong-function-name-on-the-cu.md) records that Entangle solved the issue by correcting the function name ([commit 2de2bc00](https://github.com/Entangle-Protocol/entangle-lsd-protocol/commit/2de2bc00ca464abb1dfd3dd519134ac96cb959ce)). That repository and commit now return 404, so this patch applies the documented rename rather than a retrieved diff. The mint-target change is only for this reduced PoC: the original constructor parked the 100 LP on the chef because Convex was never successfully called.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/51369-withdrawals-are-blocked-due-to-wrong-function-name-on-the-cu.sol](patch/src/test/51369-withdrawals-are-blocked-due-to-wrong-function-name-on-the-cu.sol); [test/51369-withdrawals-are-blocked-due-to-wrong-function-name-on-the-cu_patch.sol](test/51369-withdrawals-are-blocked-due-to-wrong-function-name-on-the-cu_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_blocks_withdrawal_and_locks_lp` (control, original code) | PASS: withdrawal blocked, chef keeps 100 LP, master receives 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `wrong selector unexpectedly succeeded`; after rollback Convex still holds 100 LP; a follow-up `withdrawLP` sends 100 LP to MasterChef |
| `test_patched_withdrawLPReturnsLpToMaster` (functionality) | PASS: master receives 100 LP, chef and Convex hold 0 |
| `test_patched_nonMasterCannotWithdraw` (access control) | PASS: a stranger reverts with `master`, Convex keeps 100 LP |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed chef. "Go to the fix" stops on the `convex.withdraw` call that now succeeds.

## How to reproduce

```bash
cd /workspaces/RustroverProjects/audits/evm-hack-registry/51369-withdrawals-are-blocked-due-to-wrong-function-name-on-the-cu_exp
forge test -vvv
```

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/51369-withdrawals-are-blocked-due-to-wrong-function-name-on-the-cu.md)
- [Halborn assessment](https://www.halborn.com/audits/)
- Reduced local source: [test/51369-withdrawals-are-blocked-due-to-wrong-function-name-on-the-cu.sol](test/51369-withdrawals-are-blocked-due-to-wrong-function-name-on-the-cu.sol)
