# Securitize DSToken — unapproved `transferFrom` theft

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64373-investors-can-steal-tokens-from-other-investors-since-standa.md -->
<!-- date: 2025-10 -->

> **Vulnerability classes:** vuln/logic/missing-check · vuln/access-control/broken-logic

> **Reproduction:** Local synthetic; `forge test -vvv` passes offline in [this folder](.).

## Key info

| Field | Value |
|---|---|
| Loss | 100 DST stolen from an investor with zero allowance |
| Vulnerable contract | `StandardToken` |
| Chain | Local EVM synthetic |
| Compiler | Solidity 0.8.24 |
| Bug class | Missing ERC20 spending-approval check |

## TL;DR

`StandardToken.transferFrom` calls its transfer primitive directly and never checks the owner's allowance for `msg.sender`. An arbitrary investor can therefore debit any other investor and transfer their DSToken balance to itself.

## The vulnerable code

```solidity
// FIX: allowance[_from][msg.sender] -= _value;
_transfer(_from, _to, _value); // @> VULN: transferFrom moves another investor's balance without checking spending approval.
```

## Root cause

The contract exposes the ERC20 `transferFrom` interface but omits the authorization invariant that distinguishes it from an unrestricted administrative transfer.

## Preconditions

- A victim has a positive DST balance.
- The attacker can call the token contract.

## Attack walkthrough

1. The reduction issues 500 DST to a victim account.
2. It proves the victim gave the attacker allowance `0`.
3. The attacker calls `transferFrom(victim, attacker, 100)`.
4. The unchecked transfer succeeds and the attacker receives 100 DST.

## Diagrams

```mermaid
sequenceDiagram
    participant A as Attacker
    participant T as StandardToken
    participant V as Victim
    A->>T: transferFrom(V, A, 100)
    T->>T: no allowance check
    T-->>A: credit 100 DST
    T-->>V: debit 100 DST
```

## Impact

Any investor's entire token balance is directly stealable without a signature or allowance.

## Remediation

Require and decrement `allowance[_from][msg.sender]` before the transfer, while retaining the conventional infinite-allowance behavior if intended.

## Fix

**Check and consume the spender's allowance in transferFrom.** `transferFrom` now requires
`_value <= allowance[_from][msg.sender]` and decrements that allowance before it moves the
balance. This is the fix Securitize shipped
([dstoken commit aefb895](https://github.com/securitize-io/dstoken/commit/aefb895e520d93ef0a8278ce3a7e88b2808478f5)).
Nothing else changes: the storage layout, the interface, `_transfer`, `approve` and the
`Exploit` are as before; the two comments that described the missing check are updated.

```diff
-    // Faithful behavioral reduction: no allowance read/decrement occurs here.
+    // Patched as in Securitize commit aefb895: the spender's allowance is checked and decremented first.
     function transferFrom(address _from, address _to, uint256 _value) external returns (bool) {
-        // FIX: allowance[_from][msg.sender] -= _value;
-        _transfer(_from, _to, _value); // @> VULN: transferFrom moves another investor's balance without checking spending approval.
+        require(_value <= allowance[_from][msg.sender], "Not enough allowance"); // FIX: enforce the spending approval
+        allowance[_from][msg.sender] -= _value; // FIX: consume it
+        _transfer(_from, _to, _value);
         return true;
     }
```

**Why it stops the exploit.** The theft is a single `transferFrom(victim, attacker, 100)` from an
account the victim never approved. With the fix that call compares 100 with
`allowance[victim][attacker] = 0` and reverts with `Not enough allowance` before `_transfer`
runs. The revert rolls back the whole run: the attacker holds 0 DST and the victim is never
debited (on the same state without the rollback, the victim keeps all 500 DST). An approved
spender can still move up to its allowance.

**Provenance.** Cyfrin's recommendation was that `StandardToken::transferFrom` enforce spending
approvals; Securitize fixed it in commit aefb895 (PR #5) and Cyfrin verified the fix. The commit
adds `require(_value <= allowances[_from][msg.sender], "Not enough allowance")` and
`allowances[_from][msg.sender] -= _value` before `transferImpl`; the patch applies the same two
lines to this PoC's reduction, whose mapping is `allowance` and whose transfer primitive is
`_transfer`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64373-investors-can-steal-tokens-from-other-investors-since-standa.sol](patch/src/test/64373-investors-can-steal-tokens-from-other-investors-since-standa.sol);
[test/64373-investors-can-steal-tokens-from-other-investors-since-standa_patch.sol](test/64373-investors-can-steal-tokens-from-other-investors-since-standa_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_unapprovedInvestorCanSteal` (control, original code) | PASS: attacker holds 100 DST with allowance 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Not enough allowance`; attacker 0 DST; on the same state the victim keeps 500 DST |
| `test_patched_approvedTransferFromStillWorks` (functionality) | PASS: approve 150, transferFrom 100 leaves allowance 50, 51 more reverts, the last 50 goes through |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" stops on the allowance check that now reverts.

## How to reproduce

```bash
cd /workspaces/RustroverProjects/audits/evm-hack-registry/64373-investors-can-steal-tokens-from-other-investors-since-standa_exp
forge test -vvv
```

## Sources

- [AuditVault finding #64373](https://github.com/Auditware/AuditVault/blob/main/findings/64373-investors-can-steal-tokens-from-other-investors-since-standa.md)
- [Cyfrin DSToken report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-10-cyfrin-securitize-dstoken-rebasing-v2.1.md)
- [Securitize remediation `aefb895`](https://github.com/securitize-io/dstoken/commit/aefb895e520d93ef0a8278ce3a7e88b2808478f5)
