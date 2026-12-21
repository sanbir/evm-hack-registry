# Hanji LOB: `getTraderBalance` is stale during the withdraw callback

> **Vulnerability classes:** vuln/reentrancy/read-only · vuln/logic/state-update

> **Reproduction:** cheatcode-free local synthetic. The balance write is after the token transfer. Full trace: [output.txt](output.txt). PoC: [test/56842-potential-read-only-reentrancy-mixbytes-none-xpress-markdown_exp.sol](test/56842-potential-read-only-reentrancy-mixbytes-none-xpress-markdown_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56842-potential-read-only-reentrancy-mixbytes-none-xpress-markdown.md -->
<!-- date: 2025-01 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/dex` · `severity/high` · MixBytes XPress / Hanji OnchainCLOB

## Key info

| | |
|---|---|
| **Protocol** | XPress / Hanji OnchainCLOB |
| **Finding** | MixBytes, AuditVault 56842, high |
| **Vulnerable code** | `LOB.withdraw` / `getTraderBalance` |
| **Harm** | Lender pays 1000 BOOK against a view that still shows 1000 after the collateral has already moved |
| **Chain** | local synthetic |

## TL;DR

`withdraw` sends the tokens and only then decreases `balances[trader]`. The token notifies the recipient in between. `getTraderBalance` during that callback still returns 1000. A lender that requires `getTraderBalance >= amount` transfers another 1000. The trader keeps the honest 1000 withdraw and the attacker EOA receives the extra 1000. Updating the balance before `transfer` makes the same callback see 0, so the lender pays nothing and keeps its 1000.

## The vulnerable code

```solidity
function withdraw(uint256 amount) external {
    require(balances[msg.sender] >= amount, "bal");
    token.transfer(msg.sender, amount);
    // @> VULN: storage balance is updated after the token transfer notifies the recipient
    balances[msg.sender] -= amount;
}
```

## Diagrams

```mermaid
flowchart TD
    A["Trader book balance is 1000"] --> B["withdraw transfers 1000 BOOK"]
    B --> C["Callback reads getTraderBalance"]
    C --> D["View still returns 1000"]
    D --> E["Lender sends another 1000"]
    E --> F["Book then subtracts the 1000"]
    F --> G["Attacker keeps the extra 1000"]
```

## Fix

**Decrease the trader balance before the withdraw transfer.** `LOB.withdraw` now subtracts `balances[msg.sender]` and only then calls `token.transfer`. Storage layout and the external interface stay the same. This is the Check-Effects-Interactions order Hanji recorded for the MixBytes finding ([audit report](https://github.com/mixbytes/audits_public/blob/master/Hanji/OnchainCLOB/README.md)): the client wrote that the balance is updated before the token transfer.

```diff
     function withdraw(uint256 amount) external {
         require(balances[msg.sender] >= amount, "bal");
-        // @> VULN: token transfer notifies the recipient before balances is decreased
-        token.transfer(msg.sender, amount);
         balances[msg.sender] -= amount;
+        token.transfer(msg.sender, amount);
     }
```

**Why it stops the exploit.** The same `Exploit.run()` still deposits 1000 BOOK, withdraws, and hits the token callback. `getTraderBalance` inside that callback now returns 0, so `Trader` skips `lender.borrow`. The lender keeps its 1000 BOOK, the trader holds only the honest 1000 withdraw, and the attacker EOA receives 0.

**Provenance.** MixBytes recommended updating the trader's balance prior to transferring the external tokens. The [Hanji OnchainCLOB report](https://github.com/mixbytes/audits_public/blob/master/Hanji/OnchainCLOB/README.md) marks the finding Fixed in `longgammalabs/hanji-contracts` commit `70b15ec4d9e7578248141604503843716a67d875`, and the client commentary says Check-Effects-Interactions was used. That contracts repository is no longer public, so this patch applies the same reorder to the PoC's `LOB.withdraw`. `LOBFixed` in the synthetic file is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56842-potential-read-only-reentrancy-mixbytes-none-xpress-markdown.sol](patch/src/test/56842-potential-read-only-reentrancy-mixbytes-none-xpress-markdown.sol); [test/56842-potential-read-only-reentrancy-mixbytes-none-xpress-markdown_patch.sol](test/56842-potential-read-only-reentrancy-mixbytes-none-xpress-markdown_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_borrows_against_stale_balance` (control, original code) | PASS: callback still sees 1000, lender pays 1000, attacker EOA keeps 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: callback sees 0, lender keeps 1000 BOOK, attacker EOA profit 0 |
| `test_patched_depositAndWithdrawStillWork` (honest deposit and withdraw) | PASS: credit and token balances match a 400 then 600 BOOK withdraw; the callback sees the remaining credit |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed book. "Go to the fix" stops on the `token.transfer` that now runs after the balance write.

