# Hanji LOB: `receiveTokens` credits fee-on-transfer tokens for more than it received

> **Vulnerability classes:** vuln/defi/fee-manipulation · vuln/logic/state-update

> **Reproduction:** cheatcode-free local synthetic. `LOB.receiveTokens` credits the nominal amount. Full trace: [output.txt](output.txt). PoC: [test/56840-incorrect-handling-of-fee-on-transfer-tokens-mixbytes-none-x_exp.sol](test/56840-incorrect-handling-of-fee-on-transfer-tokens-mixbytes-none-x_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56840-incorrect-handling-of-fee-on-transfer-tokens-mixbytes-none-x.md -->
<!-- date: 2025-01 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/dex` · `severity/high` · MixBytes XPress / Hanji OnchainCLOB

## Key info

| | |
|---|---|
| **Protocol** | XPress / Hanji OnchainCLOB |
| **Finding** | MixBytes, AuditVault 56840, high |
| **Vulnerable code** | `LOB.receiveTokens` |
| **Harm** | Attacker withdraws 1000 FEE that the pool never received from them. Victim credit 5000 vs 3500 tokens left |
| **Chain** | local synthetic |

## TL;DR

`receiveTokens` calls `transferFrom` and then adds the requested `amount` to the trader balance. A token that keeps 10% on the way into the book delivers 9000 of a 10000 deposit. The book still owes the attacker 10000. Withdraw pays 10000. The extra 1000 comes out of the victim's deposit. The victim was credited 5000, delivered 4500, and the pool has 3500 left, a 1500 shortfall. The fixed function measures the balance delta and reverts with `fee-on-transfer` when it is not equal to `amount`.

## The vulnerable code

```solidity
function receiveTokens(uint256 amount) external {
    token.transferFrom(msg.sender, address(this), amount);
    // @> VULN: credits `amount` with no check that the balance rose by `amount`
    balances[msg.sender] += amount;
}
```

## Diagrams

```mermaid
flowchart TD
    A["Victim deposits 5000 nominal"] --> B["Book receives 4500 and credits 5000"]
    B --> C["Attacker deposits 10000 nominal"]
    C --> D["Book receives 9000 and credits 10000"]
    D --> E["Attacker withdraws the 10000 credit"]
    E --> F["1000 extra FEE is kept"]
    F --> G["Victim is short 1500 against 3500 left"]
```

## Fix

**Revert unless the book receives the full credited amount.** `receiveTokens` now snapshots the token balance, pulls `amount`, and reverts with `fee-on-transfer` unless the balance rose by exactly `amount`. Storage layout and the external interface are unchanged. The PoC's existing `LOBFixed` contract is unchanged. This is the check MixBytes records as shipped in Hanji/XPress (`_safeTransferFromWithBalanceCheck`, [OnchainCLOB report](https://github.com/mixbytes/audits_public/blob/master/XPress/OnchainCLOB/README.md#1-incorrect-handling-of-fee-on-transfer-tokens)).

```diff
     function receiveTokens(uint256 amount) external {
-        // @> VULN: credits `amount` with no check that the balance rose by `amount`
+        uint256 beforeBal = token.balanceOf(address(this));
         token.transferFrom(msg.sender, address(this), amount);
-        balances[msg.sender] += amount;
+        uint256 got = token.balanceOf(address(this)) - beforeBal;
+        require(got == amount, "fee-on-transfer");
+        balances[msg.sender] += got;
     }
```

**Why it stops the exploit.** The first step of `run()` is the victim depositing 5000 of a token that delivers 4500. The new check sees a balance increase of 4500 and reverts with `fee-on-transfer`. The pull is undone: the victim still holds 5000, the book holds 0, the attacker never withdraws, and profit is 0.

**Provenance.** MixBytes marks the finding Fixed in `longgammalabs/hanji-contracts` commit `70b15ec4d9e7578248141604503843716a67d875`. That repository is not public, so the commit diff was not copied. The report says the revised code reverts when the balance change is not the expected amount and does not support fee-on-transfer tokens. The patch is that check on `LOB.receiveTokens`.

**Verified with Foundry.** The patched copy is [patch/src/test/56840-incorrect-handling-of-fee-on-transfer-tokens-mixbytes-none-x.sol](patch/src/test/56840-incorrect-handling-of-fee-on-transfer-tokens-mixbytes-none-x.sol). [test/56840-incorrect-handling-of-fee-on-transfer-tokens-mixbytes-none-x_patch.sol](test/56840-incorrect-handling-of-fee-on-transfer-tokens-mixbytes-none-x_patch.sol) runs the same `Exploit.run` against it.

```bash
cd 56840-incorrect-handling-of-fee-on-transfer-tokens-mixbytes-none-x_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_withdraws_more_than_delivered` (control, original code) | PASS: attacker credited 10000, pool received 9000, excess 1000, victim short 1500, pool left 3500 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `fee-on-transfer`; victim still holds 5000, book holds 0, attacker holds 0 |
| `test_patched_fullDeliveryCreditsAndWithdraws` (functionality) | PASS: a 10000 pull that delivers 10000 credits 10000 and the trader withdraws 10000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed book. "Go to the fix" stops on the `require(got == amount)` that reverts the 4500 delivery.
