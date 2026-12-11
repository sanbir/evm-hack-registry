# Shido WSHIDO — transferFrom moves tokens when allowance is zero

> **Vulnerability classes:** vuln/logic/missing-check · vuln/access-control/broken-logic

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/35628-insufficient-src-validation-allows-malicious-users-to-steal_exp.sol](test/35628-insufficient-src-validation-allows-malicious-users-to-steal_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35628-insufficient-src-validation-allows-malicious-users-to-steal.md -->
<!-- date: 2024-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — **1,000 WSHIDO** moves from a victim whose allowance is **0** |
| **Protocol** | Shido `WSHIDO.transferFrom` |
| **Vulnerable code** | The allowance deduction is skipped when the allowance is zero, and the balance update is unconditional |
| **Bug class** | Missing allowance check on transferFrom |
| **Finding** | Zokyo — Shido, May 2024 · id 35628 |
| **Report** | [Zokyo Shido report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-05-28-Shido.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/35628-insufficient-src-validation-allows-malicious-users-to-steal.md) |
| **Status** | Resolved in the audit. Reproduced here as a local synthetic of the described check. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

WSHIDO is a WETH fork. `transferFrom` deducts allowance only when `src != msg.sender` and the allowance is not zero. After that `if`, it always debits `src` and credits `dst`.

A victim with **1,000 WSHIDO** and allowance **0** loses the full balance to `transferFrom`. The fixed function reverts on that call and the victim keeps **1,000**.

`run()` does not warp.

## The vulnerable code

```solidity
if (src != msg.sender && allowance[src][msg.sender] != 0) {
    allowance[src][msg.sender] -= wad;
}
// @> VULN: zero allowance skips the branch and src is still debited
balanceOf[src] -= wad;
balanceOf[dst] += wad;
```

WETH9 requires `allowance >= wad` whenever the allowance is not `uint.max`. This fork replaced that require with a non-zero test, so the zero allowance is the path that skips the check.

## Root cause

The allowance update is not a guard. It is an optional side effect. The balance move is outside the condition, and both `src` and `dst` are arguments.

## Preconditions

- The victim's WSHIDO balance is **1,000** (18 decimals).
- `allowance[victim][attacker]` is **0**.
- No timestamp change happens inside `run()`.

## Attack walkthrough

1. Read the victim balance: **1,000**. Read the allowance: **0**.
2. `transferFrom(victim, attacker, 1000 ether)`.
3. The allowance branch is skipped. `balanceOf[victim]` becomes **0**. `balanceOf[attacker]` becomes **1,000**.

Control: the same call on the fixed token reverts with `allowance`. The victim balance stays **1,000** and the attacker balance stays **0**.

## Diagrams

```mermaid
flowchart TD
  A["Victim holds 1000 WSHIDO"] --> B["Allowance to the attacker is 0"]
  B --> C["transferFrom skips the allowance branch"]
  C --> D["Victim balance is debited by 1000"]
  D --> E["Attacker balance is 1000"]
  E --> F["Fixed transferFrom reverts and the victim keeps 1000"]
```

## Impact

Any holder who has not approved the attacker can be debited for their full balance. Here that is **1,000 WSHIDO**.

## Remediation

Require `allowance[src][msg.sender] >= wad` when `src != msg.sender`, and deduct inside that branch, matching WETH9. Do not move balances when the require fails.

## Fix

**Require the allowance in transferFrom, as WETH9 does.** The allowance branch now skips only an
infinite approval (`type(uint256).max`) instead of a zero allowance, and it starts with
`require(allowance >= wad, "allowance")` before deducting. The balance move, the storage layout
and the interface are unchanged.

```diff
     function transferFrom(address src, address dst, uint256 wad) external virtual returns (bool) {
         require(balanceOf[src] >= wad, "balance");
-        if (src != msg.sender && allowance[src][msg.sender] != 0) {
+        if (src != msg.sender && allowance[src][msg.sender] != type(uint256).max) {
+            require(allowance[src][msg.sender] >= wad, "allowance"); // FIX: WETH9's check, a zero allowance reverts
             allowance[src][msg.sender] -= wad;
         }
-        // @> VULN: zero allowance skips the branch and src is still debited
         balanceOf[src] -= wad;
         balanceOf[dst] += wad;
         return true;
```

**Why it stops the exploit.** The attack relies on a zero allowance skipping the allowance branch
while the balance move still runs. With the fix, a zero allowance enters the branch, and
`require(0 >= 1000e18)` reverts with `allowance` before either balance changes. `run()` is rolled
back: the attacker ends with 0 WSHIDO, and a victim who already held 1,000 WSHIDO keeps all of it.

**Provenance.** Zokyo recommends refactoring `transferFrom` to handle `src != msg.sender` and deduct
accordingly. The finding is marked Resolved, and the retest says the updated WSHIDO prevents the
theft, but the report does not publish the fixed source or a fix commit. Since the report describes
WSHIDO as a fork of mainnet WETH9, the patch restores WETH9's branch (skip only for an infinite
approval, otherwise require the allowance and deduct it), with the `allowance` reason string the
PoC's own `WSHIDOFixed` uses.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35628-insufficient-src-validation-allows-malicious-users-to-steal.sol](patch/src/test/35628-insufficient-src-validation-allows-malicious-users-to-steal.sol);
[test/35628-insufficient-src-validation-allows-malicious-users-to-steal_patch.sol](test/35628-insufficient-src-validation-allows-malicious-users-to-steal_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_steals_with_zero_allowance` (control, original code) | PASS: allowance 0, attacker receives 1,000 WSHIDO, victim balance 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `allowance`; attacker holds 0; a victim pre-funded with 1,000 WSHIDO keeps 1,000 |
| `test_patched_approvedTransferFromWorks` (functionality) | PASS: a spender approved for 400 pulls 400, the allowance drops to 0, one more wei reverts |
| `test_patched_infiniteApprovalAndSelfTransferWork` (functionality) | PASS: an infinite approval is not decremented; a holder moves its own 200 via `transferFrom` without approval |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" stops on the allowance check that now reverts.

## Sources

- [AuditVault finding 35628](https://github.com/Auditware/AuditVault/blob/main/findings/35628-insufficient-src-validation-allows-malicious-users-to-steal.md)
- [Zokyo Shido, 28 May 2024](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-05-28-Shido.md)

### Taxonomy

- `severity/high`
- `vuln/logic/missing-check`
- `vuln/access-control/broken-logic`
