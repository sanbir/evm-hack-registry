# UniActionPolicy — two spends move 120 USD through a 100 USD limit

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/wrong-condition · vuln/access-control/broken-logic

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/42095-uniactionpolicy-does-not-persist-usages-cantina-none-biconom.md -->
<!-- date: 2024-08 -->

## Key info

| | |
|---|---|
| **Protocol** | Biconomy / Rhinestone Smart Sessions |
| **Finding** | Cantina UniActionPolicy usage not stored, AuditVault 42095 |
| **Vulnerable code** | `UniActionPolicy.check` |
| **Harm** | Two spends of 60 USD move **120 USD** through a **100 USD** limit. The excess is **20 USD**. Stored usage stays 0 |
| **Chain** | local synthetic |

## TL;DR

`check` takes `ParamRule memory` and is `view`. The line that adds the spend to `rule.usage.used` updates the copy and cannot write storage. The next call still reads `used == 0`. A limit of 100 USD therefore accepts 60 USD and then another 60 USD. The account sends 120 USD. Persisting `used` on the storage rule makes the second spend revert, and 60 USD stays in the account.

## The vulnerable code

Pre-fix `UniActionLib.check` (erc7579/smartsessions, before PR 76):

```solidity
function check(ParamRule memory rule, bytes calldata data) internal view returns (bool) {
    bytes32 param = bytes32(data[4 + rule.offset:4 + rule.offset + 32]);
    if (rule.isLimited) {
        if (rule.usage.used + uint256(param) > rule.usage.limit) {
            return false;
        }
        // @> VULN: rule is a memory copy and check is view, so this increment never lands in storage
        rule.usage.used += uint256(param);
    }
    return true;
}
```

`checkAction` loads the storage rule into that memory argument, then ignores the mutated copy. PR 76 changes the argument to `ParamRule storage` and drops `view`.

## Root cause

A usage limit is a value that has to survive the call. Adding into a memory struct inside a view function does not. The comparison `used + amount > limit` always starts from the stored 0, so every spend is judged alone against the full limit.

## Preconditions

The account holds 120 USD. The action policy is initialized with one limited rule: limit 100 USD, used 0, amount at calldata offset 32. The spender calls `spend(60)` twice. No other role is required.

## Attack walkthrough

1. The account is funded with 120 USD. The policy limit is set to 100 USD and stored usage is 0.
2. The first `spend(60)` builds a `transfer` payload. `check` reads amount 60. `0 + 60` is under 100, so it returns success. The memory `used` becomes 60 and is discarded.
3. The account transfers 60 USD to the spender. Storage `used` is still 0.
4. The second `spend(60)` does the same comparison against 0. It also returns success. The account transfers another 60 USD.
5. The spender holds 120 USD. The account holds 0. `120 - 100 = 20` USD moved past the limit. `used()` is still 0.

The control passes `ParamRule storage` and writes `used`. The first spend stores 60. The second spend hits `60 + 60 > 100`, `checkAction` returns failure, and `spend` reverts with `limit`. The spender holds 60 USD and the account still holds 60 USD.

## Diagrams

```mermaid
flowchart TD
    A["Policy limit is 100 USD and stored used is 0"] --> B["First spend of 60 USD passes on a memory copy"]
    B --> C["Account transfers 60 USD and storage used stays 0"]
    C --> D["Second spend of 60 USD passes against the same 0"]
    D --> E["Account transfers another 60 USD"]
    E --> F["Spender holds 120 USD, which is 20 over the limit"]
```

## Impact

The session was allowed to move at most 100 USD. It moves 120 USD, 20 USD more than the limit, and the usage slot that should have stopped the second call is still 0. Further spends of 60 USD would also pass. Writing `used` in storage stops the second spend. Only the first 60 USD leaves, and the other 60 USD stays in the account.

## Remediation

Accept `ParamRule storage` and remove `view`, which is what PR 76 does. The addition then updates the slot `checkAction` reads on the next call. Keep the comparison before the write so a spend over the remaining budget does not increase `used`.

## Fix

**Persist UniActionPolicy usage by writing the storage rule.** `check` now takes `ParamRule storage` and is no longer `view`. `checkAction` loads `rules[account]` as storage and drops `view`, so the increment lands in the slot the next call reads. Storage layout and the external interface stay the same. This is the fix Rhinestone shipped ([PR 76](https://github.com/erc7579/smartsessions/pull/76)).

```diff
-    function checkAction(address account, uint256 value, bytes calldata data) external view returns (uint256) {
+    function checkAction(address account, uint256 value, bytes calldata data) external returns (uint256) {
         require(value == 0, "value");
-        ParamRule memory rule = rules[account];
+        ParamRule storage rule = rules[account];
         if (!check(rule, data)) return VALIDATION_FAILED;
         return VALIDATION_SUCCESS;
     }

-    function check(ParamRule memory rule, bytes calldata data) internal view returns (bool) {
+    function check(ParamRule storage rule, bytes calldata data) internal returns (bool) {
         bytes32 param = bytes32(data[4 + rule.offset:4 + rule.offset + 32]);
         if (rule.isLimited) {
             if (rule.usage.used + uint256(param) > rule.usage.limit) {
                 return false;
             }
-            // @> VULN: rule is a memory copy and check is view, so this increment never lands in storage
+            // FIX: rule is storage and check is not view, so this increment persists
             rule.usage.used += uint256(param);
         }
         return true;
```

**Why it stops the exploit.** The first `spend(60)` writes `used = 60`. The second `spend(60)` reads that stored 60, `60 + 60` is over the 100 limit, and `check` returns false. `spend` reverts with `limit`. `run()` reverts as a whole, so the 120 USD mint is rolled back with it and the spender receives nothing. On the original code the same two spends moved 120 USD and left stored `used` at 0.

**Provenance.** Cantina recommended changing `check()` to take storage and drop `view`. Rhinestone shipped that signature change in PR 76. In the real contract `checkAction` already passed a storage rule through `UniActionLib`. This PoC copied the rule into memory first, so the patch also loads `ParamRule storage` and drops `view` on `checkAction`; otherwise the storage parameter would not compile.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/42095-uniactionpolicy-does-not-persist-usages-cantina-none-biconom.sol](patch/src/test/42095-uniactionpolicy-does-not-persist-usages-cantina-none-biconom.sol); [test/42095-uniactionpolicy-does-not-persist-usages-cantina-none-biconom_patch.sol](test/42095-uniactionpolicy-does-not-persist-usages-cantina-none-biconom_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_two_spends_exceed_limit_by_20` (control, original code) | PASS: taken 120 USD, account 0, stored used 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `limit`; spender holds 0 USD |
| `test_patched_usagePersistsAndLimitHolds` (honest spends still work) | PASS: first 60 stored, second 60 refused, remaining 40 succeeds, used 100 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed policy. "Go to the fix" stops on the `return false` that refuses the second 60 USD spend.

## How to reproduce

```bash
cd 42095-uniactionpolicy-does-not-persist-usages-cantina-none-biconom_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/42095-uniactionpolicy-does-not-persist-usages-cantina-none-biconom.md
- Cantina report: https://cdn.cantina.xyz/reports/cantina_rhinestone_smartsessions_external_policies_aug2024.pdf
- Vulnerable check: https://github.com/erc7579/smartsessions/blob/a6fc609c6357733e000a08705a99f613ce8841ed/contracts/external/policies/UniActionPolicy.sol (`check`, 2024-08, before PR 76)
- Fix: https://github.com/erc7579/smartsessions/pull/76
