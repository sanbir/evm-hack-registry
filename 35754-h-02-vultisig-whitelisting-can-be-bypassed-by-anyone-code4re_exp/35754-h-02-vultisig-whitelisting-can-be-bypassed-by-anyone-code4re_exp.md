# Vultisig — whitelist index zero lets every unlisted buyer purchase

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/access-control/missing-validation · vuln/logic/missing-check

> **Reproduction:** self-contained Foundry PoC with no fork, RPC, or cheatcodes. Full trace: [output.txt](output.txt). Driver: [test/35754-h-02-vultisig-whitelisting-can-be-bypassed-by-anyone-code4re_exp.sol](test/35754-h-02-vultisig-whitelisting-can-be-bypassed-by-anyone-code4re_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35754-h-02-vultisig-whitelisting-can-be-bypassed-by-anyone-code4re.md -->
<!-- date: 2024-06 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/wallet` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · genome: `wrong-condition` · `permanent` · `account-ownership`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — any account with the default whitelist index zero passes a launch gate configured for an index limit above zero. |
| **Protocol** | [Vultisig](https://code4rena.com/reports/2024-06-vultisig) |
| **Vulnerable code** | whitelist purchase validation |
| **Finding** | Code4rena Vultisig, 2024-06 · #35754 (H-02) · reporter **leegh** |
| **Status** | Audit finding; local reduction shows an unlisted buyer receiving 100 VULT. |
| **Compiler** | `^0.8.24` (local reduction) |

## TL;DR

The whitelist map returns zero for an account that has never been added. The
validation only rejects an index above the configured maximum. With a maximum of
10, index zero is not above the maximum, so an unlisted account passes exactly as
though it had a valid entry.

The local PoC enables a limit of 10, does not grant the attacker a whitelist
index, and completes a 100-token purchase. The asserted balance demonstrates the
launch restriction has been bypassed.

## The vulnerable code

```solidity
if (_allowedWhitelistIndex == 0 || _whitelistIndex[to] > _allowedWhitelistIndex) {
    revert NotWhitelisted();
} // @> VULN: default index zero passes when allowed index is nonzero
```

The predicate bounds only the upper edge of the accepted range; it never proves
that the caller has a membership index.

## Root cause

The sentinel value for missing membership overlaps the accepted range. The check
needs both an existence test and a range test, but only the range test is present.

## Preconditions

- A whitelist-limited sale has `_allowedWhitelistIndex > 0`.
- Unlisted accounts retain the default mapping value zero.
- The attacker can invoke the normal purchase route.

## Attack walkthrough

1. The sale operator configures an allowed whitelist index of 10.
2. The attacker remains absent from the whitelist and therefore reads index zero.
3. `0 > 10` is false, so the check does not revert.
4. The sale mints 100 VULT to the unwhitelisted attacker.

## Diagrams

```mermaid
flowchart TD
    A[Unlisted buyer has index 0] --> B[Sale allows indexes through 10]
    B --> C{0 greater than 10}
    C -->|No| D[Validation passes]
    D --> E[Buyer receives VULT despite no membership]
```

## Remediation

Reject the zero sentinel in addition to values above the permitted index:

```solidity
uint256 index = _whitelistIndex[to];
if (_allowedWhitelistIndex == 0 || index == 0 || index > _allowedWhitelistIndex) {
    revert NotWhitelisted();
}
```

Use a separate boolean membership map where possible, and test the default mapping
value explicitly in whitelist tests.

## Fix

**Reject buyers whose whitelist index is zero.** `checkWhitelist()` gets a third term,
`_whitelistIndex[to] == 0`, so an account that was never added to the whitelist is rejected
with `NotWhitelisted`. Nothing else changes: the storage layout, the interface and the other
two terms of the check stay as they were. This is the condition Vultisig shipped after the
audit ([Whitelist.sol at commit 049a734](https://github.com/vultisig/vultisig-contract/blob/049a734abc9157e6d362ec53e910f8a51fc1b5cd/contracts/Whitelist.sol#L187-L191)).

```diff
-    function checkWhitelist(address pool,address to,uint256 amount) public view { pool;amount; if (_allowedWhitelistIndex == 0 || _whitelistIndex[to] > _allowedWhitelistIndex) { revert NotWhitelisted(); } // @> VULN: index zero (unlisted) passes whenever an allowed maximum is configured
+    function checkWhitelist(address pool,address to,uint256 amount) public view { pool;amount; if (_allowedWhitelistIndex == 0 || _whitelistIndex[to] == 0 || _whitelistIndex[to] > _allowedWhitelistIndex) { revert NotWhitelisted(); } // FIX: index zero means not whitelisted, so it reverts too
```

**Why it stops the exploit.** The attack relies on an unlisted buyer reading the default index
0, which is not above the allowed maximum of 10. With the fix the new term catches exactly that
value: `sale.buy(100)` reverts with `NotWhitelisted`, no purchase is recorded and the buyer ends
with 0 VULT instead of 100. Buyers with an index from 1 to the allowed maximum still pass.

**Provenance.** The audited code ([code-423n4/2024-06-vultisig, Whitelist.sol L216](https://github.com/code-423n4/2024-06-vultisig/blob/main/hardhat-vultisig/contracts/Whitelist.sol#L216))
had only the two original terms. Vultisig's post-audit `Whitelist.sol` (repo commit 049a734,
August 2024; the history before that commit is squashed, so no separate fix commit is
visible) adds `_whitelistIndex[to] == 0` and keeps `_allowedWhitelistIndex == 0`, the same
condition as the Remediation section above. The warden's recommendation in the Code4rena report
replaces the `_allowedWhitelistIndex == 0` term instead of keeping it; both versions reject the
same inputs. The patch uses the shipped condition.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35754-h-02-vultisig-whitelisting-can-be-bypassed-by-anyone-code4re.sol](patch/src/test/35754-h-02-vultisig-whitelisting-can-be-bypassed-by-anyone-code4re.sol);
[test/35754-h-02-vultisig-whitelisting-can-be-bypassed-by-anyone-code4re_patch.sol](test/35754-h-02-vultisig-whitelisting-can-be-bypassed-by-anyone-code4re_patch.sol)
runs the same `Exploit` against it.

```bash
cd evm-hack-registry/35754-h-02-vultisig-whitelisting-can-be-bypassed-by-anyone-code4re_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_unlistedBuyerBypassesWhitelist` (control, original code) | PASS: the unlisted buyer is recorded as buying 100 and holds 100 VULT |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `NotWhitelisted`; 0 VULT minted, no purchase recorded |
| `test_patched_whitelistedBuyerCanBuy` (functionality) | PASS: a buyer with index 3 buys 100 VULT under a maximum of 10; index 0, index 11 and a closed sale (maximum 0) revert; raising the maximum to 11 admits index 11 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed whitelist. "Go to the fix" stops on the `checkWhitelist` line that
now reverts for index 0.

## How to reproduce

```bash
cd /workspaces/RustroverProjects/audits/evm-hack-registry/35754-h-02-vultisig-whitelisting-can-be-bypassed-by-anyone-code4re_exp
forge test -vvv
```

## Sources

- [AuditVault finding #35754](https://github.com/Auditware/AuditVault/blob/main/findings/35754-h-02-vultisig-whitelisting-can-be-bypassed-by-anyone-code4re.md)
- [Code4rena Vultisig report](https://code4rena.com/reports/2024-06-vultisig)

*Reference: Code4rena Vultisig finding H-02, curated by AuditVault.*
