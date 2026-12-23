# Autonomint odos data manipulation — AuditVault 45457

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45457.md -->
<!-- date: 2024-11 -->

> **Vulnerability classes:** vuln/input-validation/wrong-type · vuln/logic/missing-validation

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 45457 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/45457-autonomint-odos-data.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

The assembled Odos payload is trusted without checking its amount or route.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/45457-autonomint-odos-data.sol](test/45457-autonomint-odos-data.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

## Root cause

The vulnerable operation omits the validation or state update required by the report, so the resulting state no longer matches the intended invariant.

## Preconditions

The affected entry point is deployed and reachable; no privileged role is needed in this reduced reproduction.

## Attack walkthrough

1. Deploy the reduced victim from `Exploit`.
2. Execute the reported call sequence.
3. Assert the resulting state mismatch in `test_exploit`.

## Diagrams

```mermaid
flowchart TD
    A[Attacker] --> B[Vulnerable entry point]
    B --> C[Missing check or state update]
    C --> D[Incorrect state / denial of service]
```

## Remediation

Validate caller-controlled inputs and perform the accounting/state transition atomically before any external effect. Add a regression test for the reported invariant.

## Fix

**Accept only an Odos payload built for the caller's own position.** `execute` now starts with
`require(assembledAmount == positionAmountToSwap[msg.sender], ...)`: the payload's input amount
must be the amount the caller's own position has to swap. The new `positionAmountToSwap` mapping
is appended after `output` and set for the deployer (the borrower) in a new constructor; the rest
of the contract, the storage order of existing state and the interface are unchanged.

```diff
 contract Vulnerable {
-    uint256 public output; function execute(uint256 assembledAmount) external { output = assembledAmount; }
+    uint256 public output; mapping(address => uint256) public positionAmountToSwap; constructor() { positionAmountToSwap[msg.sender] = 0.05 ether; } function execute(uint256 assembledAmount) external { require(assembledAmount == positionAmountToSwap[msg.sender], "execute: payload not built for this position"); output = assembledAmount; }
 }
```

**Why it stops the exploit.** The exploit is the borrower; its position has 0.05 ether of
remaining collateral to swap, but it calls `bug.execute(999)` with a payload for 999 wei, the
reduced form of reusing a signed `odosAssembledData` built for another withdrawal. With the fix
that call reverts with `execute: payload not built for this position`, so `output` stays 0 and
the exploit records no success. A borrower who submits the payload for its own position still
swaps the full 0.05 ether.

**Provenance.** The Sherlock finding
([issue #345](https://github.com/sherlock-audit/2024-11-autonomint-judging/issues/345))
recommends that `odosAssembledData` and its signature be valid only for one borrower's specific
borrowing index. The sponsor confirmed it and Sherlock lists the fix as Autonomint/Blockchain
PR #15, but that repository is private, so the shipped diff could not be checked; the patch
implements the recommendation. In the real `borrowing.withDraw` the backend signature would cover
the borrower and index (and so the amount to swap); the reduced model has no signature, only the
payload's input amount and the caller, so the binding is modelled as "the payload's amount must be
this caller's position's amount to swap". The 0.05 ether position size is the figure from the
finding's example.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45457-autonomint-odos-data.sol](patch/src/test/45457-autonomint-odos-data.sol);
[test/45457-autonomint-odos-data_patch.sol](test/45457-autonomint-odos-data_patch.sol) runs the
same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the 999-wei payload is accepted and `output` becomes 999 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` reverts with `execute: payload not built for this position`; `output` stays 0 |
| `test_patched_matchingPayloadStillSwaps` (functionality) | PASS: the borrower's own 0.05 ether payload is accepted; `output` is 0.05 ether |
| `test_patched_otherBorrowerCannotReusePayload` (functionality) | PASS: an account without that position cannot submit the 0.05 ether payload |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `bug.execute(999)` call that now
reverts. The added check itself is line 7 of the same file (`Vulnerable.execute`, marked as
changed); the step sits on the calling line because the Playground has no source view for the
`Vulnerable` instance the exploit creates.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45457.md
- Original report: https://github.com/sherlock-audit/2024-11-autonomint-judging
- Synthetic reduction: test/45457-autonomint-odos-data.sol (local reduction)

*Reference: [AuditVault finding 45457](https://github.com/Auditware/AuditVault/blob/main/findings/45457.md)*
