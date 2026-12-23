# Autonomint redeemYields accounting — AuditVault 45456

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45456.md -->
<!-- date: 2024-11 -->

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/access-control/missing-auth

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 45456 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/45456-autonomint-redeem-yields.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

The caller’s ABOND is debited while redemption state is credited to a different user.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/45456-autonomint-redeem-yields.sol](test/45456-autonomint-redeem-yields.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Require the caller to be the user whose yields are redeemed.** `redeemYields` now starts with
`require(msg.sender == user, "caller is not user")`, so the account whose bond is debited and the
account the redemption is booked for are always the same. Nothing else changes: same storage
layout, same function signature, same line.

```diff
 contract Vulnerable {
-    mapping(address => uint256) public bond; function seed(address who) external { bond[who] = 100; } function redeemYields(address user, uint256 amount) external { bond[msg.sender] -= amount; bond[user] += amount; }
+    mapping(address => uint256) public bond; function seed(address who) external { bond[who] = 100; } function redeemYields(address user, uint256 amount) external { require(msg.sender == user, "caller is not user"); bond[msg.sender] -= amount; bond[user] += amount; }
 }
```

**Why it stops the exploit.** The attack seeds the `Exploit` contract with 100 bond and then calls
`redeemYields(0xBEEF, 10)`: on the original code the `Exploit` is debited 10 while the redemption is
booked for `0xBEEF` (90 / 10). With the fix `msg.sender` (the `Exploit`) differs from `user`
(`0xBEEF`), so the call reverts with `caller is not user` and the revert unwinds all of `attack()`:
nothing is debited, nothing is booked for `0xBEEF`, `success` stays false. Replaying the same
cross-user redemption after seeding leaves the caller at 100 and `0xBEEF` at 0. In the real
protocol this is what stops an attacker from burning cheaply bought ABOND from one address while
`Treasury::withdrawFromExternalProtocol` pays out ETH computed from another address's older
`ethBacked` / `cumulativeRate` state.

**Provenance.** The finding's recommended mitigation: "Enforce `msg.sender` to be equal to `user`"
([Sherlock issue #271](https://github.com/sherlock-audit/2024-11-autonomint-judging/issues/271)).
The issue is labelled Sponsor Confirmed / Will Fix and links Autonomint's fix PR
(`Autonomint/Blockchain#15`), but that repository is private, so the shipped code could not be
checked; the patch implements the recommendation as written.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45456-autonomint-redeem-yields.sol](patch/src/test/45456-autonomint-redeem-yields.sol);
[test/45456-autonomint-redeem-yields_patch.sol](test/45456-autonomint-redeem-yields_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the `Exploit` is debited 10 (100 → 90) while 10 is booked for `0xBEEF` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` reverts with `caller is not user`; caller bond 100, `0xBEEF` 0 |
| `test_patched_selfRedeemStillWorks` (functionality) | PASS: a user redeeming for itself succeeds, other accounts untouched, over-redeeming still reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. The changed line is line 7 of the same file (the new
`require` in `Vulnerable.redeemYields`, marked as added). "Go to the fix" stops on the
`redeemYields(0xBEEF, 10)` call in `attack()` as its revert comes back, because the `Vulnerable`
instance the `Exploit` creates has no source view of its own in the Playground.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45456.md
- Original report: https://github.com/sherlock-audit/2024-11-autonomint-judging
- Synthetic reduction: test/45456-autonomint-redeem-yields.sol (local reduction)

*Reference: [AuditVault finding 45456](https://github.com/Auditware/AuditVault/blob/main/findings/45456.md)*
