# Basis MultiDistributor — unprotected minimum-distribution list growth

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/dos/unbounded-loop
>
> **Reproduction:** local synthetic Foundry reduction; the complete passing trace is in [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/16760-setminimumdistribution-is-not-protected-trailofbits-basis-pd.md -->
<!-- date: 2022-01 -->

## Key info

| Field | Value |
|---|---|
| Loss | An arbitrary caller appends 32 entries, increasing distribution work from 1 to 33 iterations. |
| Vulnerable contract | `MultiDistributor.setMinimumDistribution` in [test/16760-setminimumdistribution-not-protected.sol](test/16760-setminimumdistribution-not-protected.sol) |
| Attacker EOA | `0x1111111111111111111111111111111111111111` |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.run()` |
| Chain · block · date | Ethereum model · block 0 · synthetic |
| Compiler | Solidity `^0.8.24` |
| Bug class | Missing authorization on unbounded list mutation |

## TL;DR

`setMinimumDistribution` is documented for trusted participants, but anyone can append token addresses. Repeated zero-minimum entries inflate every distribution loop and can eventually cause a gas-limit denial of service.

## Background

The minimum-distribution threshold exists to prevent negligible entries. It is ineffective when untrusted callers can add entries without governance or owner authorization.

## The vulnerable code

```solidity
function setMinimumDistribution(address token, uint256 tokenMinDistribution) external {
    if (tokenIdx[token] == 0) tokens.push(token);
    // @> VULN: intended trusted-participant operation has no access check.
    minDistribution[token] = tokenMinDistribution;
}
```

## Root cause

The mutator is public and unbounded while `distribute` iterates the entire `tokens` array. No role, allowlist, or cap protects the expensive state transition.

## Preconditions

- `setMinimumDistribution` is externally callable.
- Distribution operations iterate all registered tokens.
- An attacker can submit repeated transactions (or a loop in one transaction).

## Attack walkthrough

1. Add 32 unique token addresses with minimum distribution zero.
2. Invoke `distribute`; it loops 33 entries instead of the baseline one.
3. The passing trace records the enlarged loop at [output.txt:4](output.txt#L4).

## Diagrams

```mermaid
flowchart LR
    A[Untrusted caller] -->|32 setter calls| L[Token list grows]
    L --> D[distribute loops every entry]
    D --> G[Gas cost / DoS pressure]
```

## Remediation

Restrict the setter to an owner, controller, or allowlist and cap the list length. Consider a mapping-based distribution registry or bounded iteration rather than an attacker-controlled array.

## Fix

**Make the minimum-distribution setter internal.** `setMinimumDistribution` is renamed to
`setMinimumDistribution_` and made `internal`, the fix Basis shipped for this finding (TOB-Basis-020,
recorded as Fixed in the [Trail of Bits report's Detailed Fix Log](https://github.com/trailofbits/publications/blob/master/reviews/basis.pdf)).
Only the distributor's own trusted code (or a contract built on it) can register a distribution.
The function body, the storage layout and `distribute()` are unchanged.

```diff
-    function setMinimumDistribution(address token, uint256 tokenMinDistribution) external {
+    function setMinimumDistribution_(address token, uint256 tokenMinDistribution) internal {
         uint256 idx = tokenIdx[token];
         if (idx == 0) {
             tokenIdx[token] = idx = tokens.length;
             tokens.push(token);
         }
-        // @> VULN: intended trusted-participant operation has no access check.
+        // FIX: internal: only the contract's own trusted code can register a distribution.
         minDistribution[token] = tokenMinDistribution;
     }
```

The patched copy of the PoC's `Exploit` still sends the same `setMinimumDistribution(address,uint256)`
calldata. It goes through a one-function interface, because the patched contract no longer
declares that function:

```diff
-            distributor.setMinimumDistribution(address(uint160(i + 1)), 0);
+            IMultiDistributorV1(address(distributor)).setMinimumDistribution(address(uint160(i + 1)), 0);
```

**Why it stops the exploit.** The attack relies on any caller being able to append to `tokens`.
With the fix, the distributor has no external function for that selector and no fallback. The
first of the 32 calls reverts with empty data and `run()` reverts with it. `tokens` keeps its
single entry, and `distribute()` is never called, so the 33 iterations of the vulnerable run never
happen.

**Provenance.** Trail of Bits recommended making `MultiDistributor` ownable, controllable or
whitelistable. Basis instead closed the external entry point (the report's fix log, Finding 20), and the patch
follows that. An owner check would not block this PoC's model anyway: the `Exploit` deploys the
distributor itself, so it would become the owner.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/16760-setminimumdistribution-not-protected.sol](patch/src/test/16760-setminimumdistribution-not-protected.sol);
[test/16760-setminimumdistribution-not-protected_patch.sol](test/16760-setminimumdistribution-not-protected_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_untrusted_user_can_grow_distribution_list` (control, original code) | PASS: 32 entries appended, 33 tokens, `distribute()` iterates 33 times |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts on the first setter call; 1 token, 0 distribution iterations |
| `test_patched_untrustedCallerCannotRegister` | PASS: a direct call to the old setter by an outside account fails; list unchanged |
| `test_patched_trustedRegistrationAndDistributeWork` | PASS: an owner-gated wrapper registers and updates a token through `setMinimumDistribution_`; a non-owner is rejected; `distribute()` iterates the 2 registered tokens |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed distributor. "Go to the fix" stops on the first setter call, which
now reverts.

## How to reproduce

```bash
cd evm-hack-registry/16760-setminimumdistribution-not-protected_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding #16760](https://github.com/Auditware/AuditVault/blob/main/findings/16760-setminimumdistribution-is-not-protected-trailofbits-basis-pd.md)
- [Trail of Bits Basis review](https://github.com/trailofbits/publications/blob/master/reviews/basis.pdf)
- [Synthetic test](test/16760-setminimumdistribution-not-protected.sol)

*Reference: https://github.com/trailofbits/publications/blob/master/reviews/basis.pdf*
