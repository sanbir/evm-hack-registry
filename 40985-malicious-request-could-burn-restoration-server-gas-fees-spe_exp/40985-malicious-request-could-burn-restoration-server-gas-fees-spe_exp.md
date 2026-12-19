# Overprotocol — a contract restore target sticks the server's fee

> **Vulnerability classes:** vuln/dos/griefing · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/40985-malicious-request-could-burn-restoration-server-gas-fees-spe.md -->
<!-- date: 2024-05 -->

## Key info

| | |
|---|---|
| **Protocol** | Overprotocol |
| **Finding** | Spearbit, May 2024, AuditVault 40985 |
| **Vulnerable code** | `fulfill` spends the server fee before rejecting a contract target |
| **Harm** | 100 of the server's balance is stuck. The checked path spends 0. |
| **Chain** | local synthetic (audited restoration rule) |

## TL;DR

`GetRestorationProof` does not ask whether the target is a contract. `Restore` then cannot apply the proof, but the server has already paid for the attempt.

Here the server holds 100. One request against a contract target subtracts that 100 and transfers it to a stuck box. The restore returns without completing. A path that checks `target.code.length` first leaves the 100 where it was. After the buggy call the balance is already 0, so the checked call also moves nothing further. The stuck balance stays 100.

## The vulnerable code

```solidity
require(balance >= FEE, "server balance");
balance -= FEE;
// @> VULN: a contract target is not rejected before the server's fee is spent.
token.transfer(stuck, FEE);
if (target.code.length != 0) {
    return;
}
```

`FEE` is 100, the server's whole balance.

## Root cause

The proof builder and the restore disagree. The builder will produce a proof for a contract. The restore rejects that target. The fee is taken on the way in, and a failed restore does not refund it. Repeating the request spends whatever the server still has. One request is enough when the fee equals the balance.

## Preconditions

The server's balance is 100. The target is a deployed contract, so `code.length` is not zero. The caller is any requester. One transaction.

## Attack walkthrough

1. Mint 100 to the server and set its balance mirror to 100.
2. Confirm the target has code.
3. `fulfill(target)` subtracts 100 and transfers it.
4. The code-size check then returns. The box holds 100. The server balance is 0.
5. `fulfillChecked(target)` returns before the transfer. The box is still 100.

## Diagrams

```mermaid
flowchart TD
    A["Server balance is 100"] --> B["Requester names a contract"]
    B --> C["VULN: fee of 100 is transferred first"]
    C --> D["Restore sees contract code and returns"]
    D --> E["100 sits in the stuck box"]
    E --> F["Checked path would have spent 0"]
```

## Impact

The restoration server loses 100. The requester pays nothing. Pointing every request at a contract spends the balance down to 0.

## Remediation

Reject a contract target before paying the fee, which is what `fulfillChecked` does.

## Fix

**Reject a contract target before spending the restoration fee.** `fulfill` reverts with `restoration is disabled for contract account` when `target.code.length` is not zero, before `balance` is reduced and before the fee token is transferred. That is the only change: the storage layout and the external interface stay as they are. This is the check kairos ships in `GetRestorationProof` ([20f5871e52](https://github.com/overprotocol/kairos/blob/20f5871e5203db3b533ef19052e1e9a5f2f6fffa/internal/ethapi/api.go#L2287-L2290)).

```diff
     function fulfill(address target) external {
+        // A contract target is rejected before the fee is spent.
+        if (target.code.length != 0) {
+            revert("restoration is disabled for contract account");
+        }
         require(balance >= FEE, "server balance");
         balance -= FEE;
-        // @> VULN: a contract target is not rejected before the server's fee is spent.
         token.transfer(stuck, FEE);
-        if (target.code.length != 0) {
-            return;
-        }
     }
```

**Why it stops the exploit.** `run()` funds the server with 100 and calls `fulfill` on a contract target. The patched call reverts with `restoration is disabled for contract account` before the transfer, so the box stays at 0 and the mint and `fund` roll back. After a fresh mint of 100, the same `fulfill` reverts again: server balance 100, server token balance 100, box 0. An account with no code still pays once (box 100, server balance 0). A contract target in between reverts and leaves that 100 in place, and a later account with no code pays a second 100 (box 200, server balance 0).

**Provenance.** Spearbit asked `GetRestorationProof` to reject a contract address before a proof is built. Commit `20f5871e52` (`Add state expiry feature`) does that: a non-empty code hash returns `restoration is disabled for contract account` before any proof work, and again for each historical state. The parent of that commit has no `GetRestorationProof`. The lines the finding cites (`api.go` L800–L848) are an earlier draft; the published function is at L2282. This file has no proof builder, so the patch puts that check and that error in `fulfill`, which is where the 100 moves. `fulfillChecked` still returns without paying. A bare return in `fulfill`, matching `fulfillChecked`, keeps the fee too, but via-IR compiled that body onto `fulfillChecked`'s lines, so the changed lines never showed up in the patched recording. The revert is the error the client returns, and it is the line this run hits. No caller list was added.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/40985-malicious-request-could-burn-restoration-server-gas-fees-spe.sol](patch/src/test/40985-malicious-request-could-burn-restoration-server-gas-fees-spe.sol);
[test/40985-malicious-request-could-burn-restoration-server-gas-fees-spe_patch.sol](test/40985-malicious-request-could-burn-restoration-server-gas-fees-spe_patch.sol)
runs the same `Exploit` against it.

```bash
cd 40985-malicious-request-could-burn-restoration-server-gas-fees-spe_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_contract_target_sticks_server_fee` (control, original code) | PASS: box 100, server balance 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `restoration is disabled for contract account`; after a fresh mint, box 0, server balance 100, server tokens 100 |
| `test_patched_eoaTargetStillPaysFee` (functionality) | PASS: an account with no code pays 100; a contract target reverts and leaves the next 100; a later account with no code pays the second 100 (box 200, server balance 0) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed server. "Go to the fix" stops on the revert that rejects a contract target before the fee is transferred.

## How to reproduce

```bash
cd 40985-malicious-request-could-burn-restoration-server-gas-fees-spe_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/40985-malicious-request-could-burn-restoration-server-gas-fees-spe.md
- Spearbit report: https://github.com/spearbit/portfolio/blob/master/pdfs/Overprotocol-Spearbit-vCISO-May-2024.pdf
- The audited check is missing in `internal/ethapi/api.go` before a proof is built. This file is that missing check, with the fee moved where a balance can show it.
