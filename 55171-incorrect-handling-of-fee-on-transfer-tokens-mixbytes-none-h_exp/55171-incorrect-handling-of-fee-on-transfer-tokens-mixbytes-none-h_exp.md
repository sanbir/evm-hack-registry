# Hanji: nominal credit takes 100 from the honest balance

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/input-validation/missing

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55171-incorrect-handling-of-fee-on-transfer-tokens-mixbytes-none-h.md -->
<!-- date: 2025-04 -->

## Key info

| | |
|---|---|
| **Protocol** | Hanji |
| **Finding** | MixBytes, AuditVault 55171 |
| **Vulnerable code** | `LOB.receiveTokens` |
| **Harm** | A 1000 deposit of a 10 percent fee-on-transfer token delivers 900 and is credited as 1000. The attacker withdraws 1000 and is up 100. The book has 900 left against the honest trader's 1000 credit. The fixed path credits 900 and the attacker is flat. |
| **Chain** | local synthetic |

## TL;DR

`receiveTokens` does not measure the balance increase after `transferFrom`. The fee token keeps 100, the book receives 900, and the credit increases by 1000. Withdrawing the credit pulls 100 of the honest trader's tokens.

## The vulnerable code

```solidity
            // @> VULN: credit increases by `amount`, not by the tokens that arrived
            credit[from] += amount;
```

## Root cause

The credit uses the requested amount. A fee-on-transfer token delivers less than that amount.

## Preconditions

The book already holds 1000 backing an honest credit of 1000. The attacker's token takes a 10 percent fee on `transferFrom` and pays that fee to the attacker.

## Attack walkthrough

1. Approve a 1000 pull. See [output.txt](output.txt).
2. `receiveTokens` pulls 1000. The book receives 900.
3. Credit increases by 1000.
4. The attacker withdraws 1000.
5. Attacker profit is 100.
6. The honest credit of 1000 is backed by 900. The fixed path credits 900 and profit is 0.

## Diagrams

```mermaid
flowchart TD
    A["Pull 1000 of a fee token"] --> B["Book receives 900"]
    B["Book receives 900"] --> C["Credit increases by 1000"]
    C["Credit increases by 1000"] --> D["Withdraw 1000"]
    D["Withdraw 1000"] --> E["Honest balance is short 100"]
```

## Impact

The honest trader's 1000 credit is backed by 900. The attacker nets 100. Crediting the measured balance delta removes the profit.

## Remediation

Credit `balanceAfter - balanceBefore` from the `transferFrom`, and revert if that delta is not the expected amount.

## Fix

**Revert unless the book receives the full credited amount.** On the nominal-credit path, `receiveTokens` now requires the token balance to rise by exactly `amount` before it credits that amount. Storage layout and the external interface are unchanged. The pre-existing `measureDelta` branch, which credits the balance delta, is unchanged. This is the check MixBytes records as shipped in Hanji (`_safeTransferFromWithBalanceCheck`, [OnchainCLOB report](https://github.com/mixbytes/audits_public/blob/master/Hanji/OnchainCLOB/README.md#1-incorrect-handling-of-fee-on-transfer-tokens)).

```diff
         if (measureDelta) {
             credit[from] += received;
         } else {
-            // @> VULN: credit increases by `amount`, not by the tokens that arrived
+            require(received == amount, "fee-on-transfer"); // FIX: nominal credit only if the tokens arrived
             credit[from] += amount;
         }
```

**Why it stops the exploit.** The attack pulls 1000 of a token that delivers 900 and pays the 100 fee back to the attacker, then withdraws a 1000 credit. The new check sees a balance increase of 900 and reverts with `fee-on-transfer`. The pull is undone: the attacker still holds 1000, the book still holds 1000, the honest credit is still 1000, and profit is 0.

**Provenance.** MixBytes marks the finding Fixed in `longgammalabs/hanji-contracts` commit `70b15ec4d9e7578248141604503843716a67d875`. That repository is not public, so the commit diff was not copied. The report says the revised code reverts when the balance change is not the expected amount and does not support fee-on-transfer tokens. The patch is that check. The Remediation note above also says to credit the measured delta; crediting a short delivery is the path this PoC already demonstrates with `measureDelta`, and it is not the path the report says Hanji shipped.

**Verified with Foundry.** The patched copy is [patch/src/test/55171-incorrect-handling-of-fee-on-transfer-tokens-mixbytes-none-h.sol](patch/src/test/55171-incorrect-handling-of-fee-on-transfer-tokens-mixbytes-none-h.sol). [test/55171-incorrect-handling-of-fee-on-transfer-tokens-mixbytes-none-h_patch.sol](test/55171-incorrect-handling-of-fee-on-transfer-tokens-mixbytes-none-h_patch.sol) runs the same `Exploit.run` against it.

```bash
cd 55171-incorrect-handling-of-fee-on-transfer-tokens-mixbytes-none-h_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_nominal_credit_takes_100_from_the_honest_balance` (control, original code) | PASS: profit 100 ether, honest shortfall 100 ether, book left with 900 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `fee-on-transfer`; attacker holds 1000 ether, book holds 1000 ether, honest credit stays 1000 ether |
| `test_patched_exactDeliveryCreditsAndWithdraws` (functionality) | PASS: a 1000 ether pull whose fee is paid to the book raises the balance by 1000 ether, credits 1000 ether, and both that depositor and the pre-seeded honest trader withdraw 1000 ether |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed book. "Go to the fix" stops on the `require(received == amount)` that reverts the 900 delivery.

## How to reproduce

```bash
cd 55171-incorrect-handling-of-fee-on-transfer-tokens-mixbytes-none-h_exp
forge test -vv
```
