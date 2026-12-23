# Autonomint downsideProtected DoS — AuditVault 45461

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45461.md -->
<!-- date: 2024-11 -->

> **Vulnerability classes:** vuln/arithmetic/underflow · vuln/dos/frozen-funds

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 45461 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/45461-autonomint-downside-dos.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

An attacker can set downsideProtected so settlement underflows and the protocol is permanently unavailable.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/45461-autonomint-downside-dos.sol](test/45461-autonomint-downside-dos.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Restrict the downside-protection setter to the borrowing contract.** `setDownside`, this
model's `CDS.updateDownsideProtected`, gets the `onlyBorrowingContract` check that `CDS.sol`
already uses elsewhere, reverting with CDS's own `CDS_OnlyBorrowCancall()`. `settle`, the storage
layout and the rest of the interface are unchanged; the only additions are the error, a
constant and the modifier.

```diff
 contract Vulnerable {
-    uint256 public downsideProtected; function setDownside(uint256 p) external { downsideProtected = p; } function settle(uint256 pnl) external view returns (uint256) { return pnl - downsideProtected; }
+    error CDS_OnlyBorrowCancall();
+    // FIX: downside protection is booked only by the protocol's borrowing contract (CDS onlyBorrowingContract).
+    address public constant BORROWING = address(0xB022);
+    modifier onlyBorrowingContract() { if (msg.sender != BORROWING) revert CDS_OnlyBorrowCancall(); _; }
+    uint256 public downsideProtected; function setDownside(uint256 p) external onlyBorrowingContract { downsideProtected = p; } function settle(uint256 pnl) external view returns (uint256) { return pnl - downsideProtected; }
 }
```

**Why it stops the exploit.** The attack depends on any caller being able to set
`downsideProtected` to `type(uint256).max`, after which every `settle` (the deposit/withdraw path
in the real CDS) underflows. With the fix, the Exploit is not the borrowing contract, so its
`setDownside` call reverts with `CDS_OnlyBorrowCancall()` and `attack()` reverts with it.
`downsideProtected` stays 0 and `settle(1)` still returns 1.

**Provenance.** The finding ([Sherlock issue #624](https://github.com/sherlock-audit/2024-11-autonomint-judging/issues/624))
recommends access control on `updateDownsideProtected()`. Autonomint confirmed it, and Sherlock
links the fix to Autonomint/Blockchain PR #15, which is not public, so the shipped diff could not
be checked. In the audited `CDS.sol` the only caller of `updateDownsideProtected` is the borrowing
contract (through `BorrowLib`), and CDS already defines `onlyBorrowingContract`, so the patch
uses that modifier. In this reduced model the `Exploit` deploys the CDS stand-in itself, so an
owner or admin set at deployment would be the attacker; the borrowing contract is therefore a
fixed address (`BORROWING`), standing in for the borrowing contract the protocol wires in.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45461-autonomint-downside-dos.sol](patch/src/test/45461-autonomint-downside-dos.sol);
[test/45461-autonomint-downside-dos_patch.sol](test/45461-autonomint-downside-dos_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `downsideProtected` set to `type(uint256).max`, `settle(1)` reverts, `success == true` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` reverts with `CDS_OnlyBorrowCancall()`; `downsideProtected == 0`, `settle(1) == 1` |
| `test_patched_untrustedCallerCannotSetDownside` | PASS: a direct call from an outside account reverts; value unchanged |
| `test_patched_borrowingContractBooksDownside` | PASS: the borrowing contract books 40e18 of downside; `settle(100e18)` returns 60e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the attacker's `setDownside` call,
which now reverts; the added `onlyBorrowingContract` check is at lines 7-11 of the same file. The
`Vulnerable` contract is created by the `Exploit` and has no source view of its own in the
Playground, so the replay cannot step into the guard line itself.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45461.md
- Original report: https://github.com/sherlock-audit/2024-11-autonomint-judging
- Synthetic reduction: test/45461-autonomint-downside-dos.sol (local reduction)

*Reference: [AuditVault finding 45461](https://github.com/Auditware/AuditVault/blob/main/findings/45461.md)*
