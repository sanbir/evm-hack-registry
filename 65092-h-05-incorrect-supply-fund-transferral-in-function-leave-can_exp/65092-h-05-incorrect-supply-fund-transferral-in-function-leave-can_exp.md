# Recall — [H-05] Incorrect supply fund transferral in leave()

> **Vulnerability classes:** severity/high · platform/code4rena · sector/staking · sector/governance
>
> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork, no RPC.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65092-h-05-incorrect-supply-fund-transferral-in-function-leave-can.md -->
<!-- date: 2025-02 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/poc` · `severity/high` · protocol Recall

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — leave() pays genesisBalance as ETH collateral instead of supply ERC20 — drains other validators |
| **Protocol** | [Recall](https://code4rena.com/reports/2025-02-recall) (IPC / subnet actor) |
| **Finding** | Code4rena 2025-02-recall · #65092 |
| **Report** | [2025-02-recall](https://code4rena.com/reports/2025-02-recall) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/65092-h-05-incorrect-supply-fund-transferral-in-function-leave-can.md) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

leave() pays genesisBalance as ETH collateral instead of supply ERC20 — drains other validators

---

## The vulnerable code

```solidity
collateralSource.transferFunds(payable(msg.sender), genesisBal); // @> VULN
```

**Fix:** Use supplySource.transferFunds for genesis refunds (as preRelease does).

---

## Root cause

See vulnerable line above. Reduced synthetic preserves the blamed statement verbatim (`@> VULN`).

---

## Preconditions

- Audited Recall / IPC contracts at contest commit `ab5f90b9`.
- Attack path as described in the Code4rena report.

---

## Attack walkthrough

1. Deploy the synthetic vulnerable surface.
2. Execute the attack in `Exploit.run()`.
3. Assert the report's concrete harm (funds / liveness / forged consensus).

---

## Diagrams

```mermaid
flowchart TD
    A["Attacker crafts inputs"] --> B["Vulnerable function executes"]
    B --> C{"Bug condition?"}
    C -- "yes" --> D["HARM: leave() pays genesisBalance as ETH collateral instead of supply ERC20 — drains other validators"]
    C -- "no" --> E["Would be safe if fixed"]
```

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as Vulnerable
    participant S as State
    A->>V: trigger
    V->>S: bad update
    Note over V: @> VULN line
    S-->>A: harm realized
```

## Remediation

Use supplySource.transferFunds for genesis refunds (as preRelease does).

---

## Fix

**Refund the genesis balance from supplySource, not collateralSource.** On a pre-bootstrap
`leave()`, the leaver's `genesisBalance` is paid back with `supplySource.transferFunds`, the
ERC20 supply token it was locked in by `preFund()`, as `preRelease()` already does. Only that
call (and its comment) changes: the storage layout, the interface and the collateral refund are
as before. This is the change upstream IPC shipped in
[consensus-shipyard/ipc#1336](https://github.com/consensus-shipyard/ipc/commit/475c9068d0bd6f253b8572d35087542713dc791c).

```diff
             if (genesisBal != 0) {
                 delete genesisBalance[msg.sender];
                 genesisCircSupply -= genesisBal;
-                // ----> vulnerable line (should be supplySource)
-                collateralSource.transferFunds(payable(msg.sender), genesisBal); // @> VULN: refunds genesis via collateralSource (ETH) not supplySource (ERC20)
+                // ----> fixed line: the genesis refund goes back in the supply asset
+                supplySource.transferFunds(payable(msg.sender), genesisBal); // FIX: refunds genesis via supplySource (ERC20), as preRelease does
                 // FIX: supplySource.transferFunds(payable(msg.sender), genesisBal);
             }
```

**Why it stops the exploit.** The attack pre-funds 10 SUP, stakes 1 wei of ETH and leaves before
bootstrap. On the original code the 10e18 genesis balance is paid out of the native collateral,
so the attacker walks away with 10 ETH of the other validators' 20 ETH while its 10 SUP stays
locked. With the fix the attacker gets its 10 SUP and its 1 wei stake back and nothing else; the
actor keeps all 20 ETH. The exploit's `require(ethAfter >= ethBefore + GENESIS, "stolen ETH")`
reverts and the whole run is rolled back.

**Provenance.** The Code4rena finding recommends replacing
`s.collateralSource.transferFunds(payable(msg.sender), genesisBalance)` with
`s.supplySource.transferFunds(payable(msg.sender), genesisBalance)` in `leave()`, and Recall
confirmed it; the report links no fix PR. Upstream IPC, the codebase Recall's subnet actor comes
from, made exactly that one-line change in `SubnetActorManagerFacet.leave()` in commit
[475c906](https://github.com/consensus-shipyard/ipc/commit/475c9068d0bd6f253b8572d35087542713dc791c)
("fix: leave subnet and relevant supply account correctly", #1336). The same commit also moved
`preRelease()`'s transfer after its balance check; that is a separate change and is not part of
this patch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65092-h-05-incorrect-supply-fund-transferral-in-function-leave-can.sol](patch/src/test/65092-h-05-incorrect-supply-fund-transferral-in-function-leave-can.sol);
[test/65092-h-05-incorrect-supply-fund-transferral-in-function-leave-can_patch.sol](test/65092-h-05-incorrect-supply-fund-transferral-in-function-leave-can_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: attacker ends with 10 ETH more, the actor is down to 10 ETH, 10 SUP stuck in the actor |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `stolen ETH`; replaying the same steps without the final check, the attacker gets 10 SUP and its 1 wei back and the actor keeps 20 ETH |
| `test_patched_leaveRefundsGenesisAndCollateral` (functionality) | PASS: a validator with 5 SUP genesis and 2 ETH stake leaves with 5 SUP and 2 ETH; another's 3 ETH stays until it leaves with exactly 3 ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `supplySource.transferFunds`
call that now returns the genesis balance in SUP.

---

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/65092-h-05-incorrect-supply-fund-transferral-in-function-leave-can.md)
- [Code4rena report 2025-02-recall](https://code4rena.com/reports/2025-02-recall)
- Reduced source: [code-423n4/2025-02-recall@ab5f90b9](https://github.com/code-423n4/2025-02-recall/tree/ab5f90b9b0322016ecce6dd71c528a935544bec5)
