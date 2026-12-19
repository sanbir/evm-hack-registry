# Streaming — recoverTokens steals rewards when depositToken == rewardToken

> **Vulnerability classes:** vuln/accounting/same-token-double-count · vuln/access-control/privileged-drain

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/42394-h-02-tokens-can-be-stolen-when-deposittoken-rewardtoken-code_exp.sol](test/42394-h-02-tokens-can-be-stolen-when-deposittoken-rewardtoken-code_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/42394-h-02-tokens-can-be-stolen-when-deposittoken-rewardtoken-code.md -->
<!-- date: 2021-11 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/token` · `platform/code4rena` · `severity/high` · genome: `wrong-condition` · `direct-drain` · `reward-accounting`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — When deposit and reward tokens are the same, recoverTokens' deposit excess formula includes the reward inventory and the creator drains user rewards |
| **Protocol** | Streaming Protocol |
| **Finding** | Code4rena — Streaming Protocol, 2021-11 · #42394 |
| **Report** | [2021-11-streaming](https://code4rena.com/reports/2021-11-streaming) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/42394-h-02-tokens-can-be-stolen-when-deposittoken-rewardtoken-code.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

When deposit and reward tokens are the same, recoverTokens' deposit excess formula includes the reward inventory and the creator drains user rewards

See the vulnerable line marked `// @> VULN` in `test/42394-h-02-tokens-can-be-stolen-when-deposittoken-rewardtoken-code.sol` and the
end-to-end `Exploit.run()` that asserts the harm.

---

## Diagrams

```mermaid
flowchart TD
    A[Setup vulnerable state] --> B[Attacker triggers vulnerable path]
    B --> C["Vulnerable line executes @> VULN"]
    C --> D[Harm asserted in run]
```

---

## Impact

When deposit and reward tokens are the same, recoverTokens' deposit excess formula includes the reward inventory and the creator drains user rewards

---

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/42394-h-02-tokens-can-be-stolen-when-deposittoken-rewardtoken-code.md)
- [Code4rena report](https://code4rena.com/reports/2021-11-streaming)
- Reduced source: synthetic reconstruction of the blamed functions from the contest repo (see finding for verbatim snippets).

## Fix

**Subtract reward inventory from same-token recoverTokens excess.** When `token == depositToken` and that address is also `rewardToken`, the deposit-branch excess now subtracts `(rewardTokenAmount + rewardTokenFeeAmount)` as well as outstanding deposits. Storage layout and the external interface are unchanged.

```diff
-            uint256 excess = MockERC20(token).balanceOf(address(this)) - (depositTokenAmount - redeemedDepositTokens);
+            uint256 excess = MockERC20(token).balanceOf(address(this)) - (depositTokenAmount - redeemedDepositTokens) - (token == rewardToken ? (rewardTokenAmount + rewardTokenFeeAmount) : 0);
```

**Why it stops the exploit.** The stream holds 1500 of the shared token: 1000 deposits and 500 rewards. The old formula treated `1500 - 1000 = 500` as recoverable excess and paid those rewards to the creator. The patched formula computes `1500 - 1000 - 500 = 0`, so `recoverTokens` transfers nothing. `Exploit.run()` then fails `require(stolen == REWARD)` with `should steal full reward inventory`, the call rolls back, and the stream still holds 1500.

**Provenance.** Code4rena H-02 recommends this same-token excess formula ([report](https://code4rena.com/reports/2021-11-streaming)). Locke later shipped a different response: `require(_rewardToken != _depositToken, "tkns")` in the stream constructor ([LockeProtocol/Locke commit 23c13f2](https://github.com/LockeProtocol/Locke/commit/23c13f263c005d4e3e3e729509cffc7cf117b01c), 10 Jan 2022). That check would revert this PoC while `Exploit` is being constructed, because the reduction deploys Locke with one token used for both roles, and a deploy-time revert cannot be recorded. The patch therefore uses the finding's formula so the same `recoverTokens` call still runs.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/42394-h-02-tokens-can-be-stolen-when-deposittoken-rewardtoken-code.sol](patch/src/test/42394-h-02-tokens-can-be-stolen-when-deposittoken-rewardtoken-code.sol); [test/42394-h-02-tokens-can-be-stolen-when-deposittoken-rewardtoken-code_patch.sol](test/42394-h-02-tokens-can-be-stolen-when-deposittoken-rewardtoken-code_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: creator stole 500 reward tokens; stream keeps 1000 deposits |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `should steal full reward inventory`; stream keeps 1500, creator holds 0 |
| `test_patched_recoverPaysOnlyStrayExcess` (functionality) | PASS: 50 stray tokens recovered; 1000 deposits and 500 rewards stay in the stream |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed Locke. "Go to the fix" stops on the excess line that now subtracts the reward inventory.
