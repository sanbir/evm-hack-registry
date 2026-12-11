# RivusTAO — rebase turns a 20% APR into a 1.25 price

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/wrong-condition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/34138-c-02-function-rebase-apply-wrong-apr-in-rivustao-pashov-audi.md -->
<!-- date: 2024-03 -->

## Key info

| | |
|---|---|
| **Protocol** | RivusTAO |
| **Finding** | Pashov Audit Group Rivus C-02, AuditVault 34138 |
| **Vulnerable code** | `RivusTAO.rebase` |
| **Harm** | The first holder receives 75 tokens instead of 72. The other holder's backing falls from 48 to 45 |
| **Chain** | local synthetic |

## TL;DR

`rebase` should raise the share price by `apr` by burning `totalShares * apr / (100 + apr)`. It burns `totalShares * apr / 100`. On 120 shares and 120 tokens, a 20% APR burns 24 shares instead of 20. The price becomes 1.25 instead of 1.20. The holder who withdraws 60 shares first receives 75 tokens. The fair amount is 72. The other holder is left with 45 tokens instead of 48.

The report walks the same formula on 100 shares: burn 20, price 1.25, instead of burn `100 * 20 / 120`. These amounts divide evenly, so both the wrong path and the fair path are exact.

## The vulnerable code

```solidity
function rebase(uint256 apr) external {
    // @> VULN: burnAmount = totalShares * apr / 100, not totalShares * apr / (100 + apr)
    uint256 burnAmount = totalShares * apr / 100;
    lastBurn = burnAmount;
    totalShares -= burnAmount;
}
```

## Root cause

Burning `apr / 100` of the shares multiplies the price by `1 / (1 - apr/100)`, which is 1.25 when apr is 20. The price multiplier that matches a 20% increase is `1.20`, and the burn that produces it is `apr / (100 + apr)`.

## Preconditions

There are 120 shares and 120 backing tokens. Two holders have 60 shares each. The admin calls `rebase(20)`. One holder withdraws immediately.

## Attack walkthrough

1. `rebase(20)` burns 24 shares. `totalShares` is 96. Price is 120/96 = 1.25.
2. The early holder withdraws 60 shares and receives 75 tokens.
3. 45 tokens remain. A 20% price would have paid 72 and left 48.
4. The excess is 3 tokens.

The control burns `120 * 20 / 120 = 20` shares, pays 72, and leaves 48.

## Diagrams

```mermaid
flowchart TD
    A["120 shares and 120 tokens"] --> B["rebase burns 24 shares for a 20 percent APR"]
    B --> C["Price becomes 1.25 instead of 1.20"]
    C --> D["First holder redeems 60 shares"]
    D --> E["Payout is 75 tokens"]
    E --> F["Other holder is backed by 45 instead of 48"]
```

## Impact

The early withdrawer takes 3 tokens that a 20% APR does not entitle them to. Those 3 tokens are missing from the remaining holder's reserve. Every daily rebase overstates the APR the same way, and the first redeemer after each rebase is paid from the others.

## Remediation

Set `burnAmount = totalShares * apr / (100 + apr)`.

## Fix

**Burn apr / (100 + apr) of the shares in rebase.** The burn formula in `rebase` changes from
`totalShares * apr / 100` to `totalShares * apr / (100 + apr)`. Nothing else changes: the storage
layout, the interface, `withdraw` and the PoC's `Exploit` are the same.

```diff
     function rebase(uint256 apr) external {
-        // @> VULN: burnAmount = totalShares * apr / 100, not totalShares * apr / (100 + apr)
-        uint256 burnAmount = totalShares * apr / 100;
+        // FIX: burn apr / (100 + apr) of the shares, so the share price rises by exactly apr percent
+        uint256 burnAmount = totalShares * apr / (100 + apr);
         lastBurn = burnAmount;
         totalShares -= burnAmount;
     }
```

**Why it stops the exploit.** The early holder profits from the 24-share burn, which puts the price
at 1.25. With the fix `rebase(20)` burns `120 * 20 / 120 = 20` shares, so the price becomes
120/100 = 1.20. The 60-share withdrawal pays 72 tokens and leaves 48 for the other holder. The
run checks that it saw the 24-share burn (`require(tao.lastBurn() == 24 ether, "burn")`). That
check now reverts with `burn`, the whole run is rolled back, and the reserve keeps its 120 tokens.

**Provenance.** This follows Pashov Audit Group's C-02 recommendation,
`totalSharesAmount * apr / (1 + apr)`. That formula takes `apr` as a fraction; this PoC passes
`apr` in percent, so the same formula is `totalShares * apr / (100 + apr)`. The report lists a
fixes-review commit (`49967a9`) in Rivus's repository. That repository is not public and the
report gives no fix status for this finding, so the code Rivus shipped could not be checked.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/34138-c-02-function-rebase-apply-wrong-apr-in-rivustao-pashov-audi.sol](patch/src/test/34138-c-02-function-rebase-apply-wrong-apr-in-rivustao-pashov-audi.sol).
[test/34138-c-02-function-rebase-apply-wrong-apr-in-rivustao-pashov-audi_patch.sol](test/34138-c-02-function-rebase-apply-wrong-apr-in-rivustao-pashov-audi_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attack` (control, original code) | PASS: 24 shares burned, early holder paid 75, 45 left for the other holder |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `burn`. The reserve keeps 120 tokens and both holders keep 60 shares. The same steps without the exploit's checks burn 20, pay 72 and leave 48 |
| `test_patched_rebaseRaisesPriceByApr` (functionality) | PASS: for APR 0, 20, 25, 50 and 100 the price rises by exactly the APR, and the burn matches the PoC's `rebaseFixed` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed contract. "Go to the fix" stops on the burn line, which now burns 20
shares.

## How to reproduce

```bash
cd 34138-c-02-function-rebase-apply-wrong-apr-in-rivustao-pashov-audi_exp
forge test -vv
```

## Sources

- AuditVault finding 34138
- https://github.com/pashov/audits/blob/master/team/md/Rivus-security-review.md
