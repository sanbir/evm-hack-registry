# Tapioca DAO — Unwhitelisted marketHelper returns malicious removeCollateral payload

> **Vulnerability classes:** missing-modifier, direct-drain, access-roles

> **Reproduction:** self-contained Foundry PoC (only `forge-std`) — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC: [test/32313-h-02-missing-check-on-helper-contract-allows-arbitrary-actio_exp.sol](test/32313-h-02-missing-check-on-helper-contract-allows-arbitrary-actio_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/32313-h-02-missing-check-on-helper-contract-allows-arbitrary-actio.md -->
<!-- date: 2024-02 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Malicious marketHelper steals victim collateral via Magnetar approval |
| **Protocol** | Tapioca DAO |
| **Vulnerable code** | `MagnetarOptionModule` (see `@>` in synthetic) |
| **Finding** | Code4rena · #32313 |
| **Report** | [https://code4rena.com/reports/2024-02-tapioca](https://code4rena.com/reports/2024-02-tapioca) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/32313-h-02-missing-check-on-helper-contract-allows-arbitrary-actio.md) |
| **Status** | Audit finding — reproduced as a standalone local PoC |
| **Compiler** | `^0.8.24` |

---

## TL;DR

Unwhitelisted marketHelper returns malicious removeCollateral payload. Harm demonstrated: **Malicious marketHelper steals victim collateral via Magnetar approval**.

---

## The vulnerable code

See `test/32313-h-02-missing-check-on-helper-contract-allows-arbitrary-actio.sol` — the blamed line is marked `// @> VULN`.

---

## Root cause

See the synthetic header comment and the AuditVault finding for the full root-cause write-up. The Playground preserves the vulnerable line verbatim and asserts the concrete harm in `Exploit.run()`.

## Attack walkthrough

1. Deploy the reduced vulnerable system (CREATE order: Cluster, BigBang, MagnetarOptionModule, MaliciousMarketHelper).
2. Seed the preconditions from the finding (approvals, balances, whitelist).
3. Execute the attack path; the `@>` line runs.
4. `require(...)` asserts the harm.

## Diagrams

```mermaid
flowchart TD
    A["Attacker / user drives entrypoint"] --> B["Vulnerable contract path"]
    B --> C["@> VULN line executes"]
    C --> D["Harm: Malicious marketHelper steals victim collateral via Magnetar"]
```

## Impact

Malicious marketHelper steals victim collateral via Magnetar approval

## Taxonomy

- missing-modifier, direct-drain, access-roles

## Fix

**Check marketHelper against the Cluster whitelist before using it.** `exitPositionAndRemoveCollateral()`
gets one more line: `marketHelper` must be whitelisted in the Cluster, exactly like the `bigBang`
market it already checks. The check replaces the `// FIX:` placeholder comment, so no other line
moves; the storage layout and the function's interface are unchanged.

```diff
         if (bigBang != address(0)) {
             require(cluster.isWhitelisted(0, bigBang), "Magnetar_TargetNotWhitelisted(bigBang)");
         }
-        // FIX: require(cluster.isWhitelisted(0, marketHelper));
+        require(cluster.isWhitelisted(0, marketHelper), "Magnetar_TargetNotWhitelisted(marketHelper)"); // FIX
```

**Why it stops the exploit.** The attack depends on Magnetar trusting whatever `Module[]`/`bytes[]`
payload the caller's helper returns, and BigBang then running it with Magnetar's approval from the
victim. With the fix, the attacker's `MaliciousMarketHelper` is rejected before it is called: `run()`
reverts with `Magnetar_TargetNotWhitelisted(marketHelper)`, the victim keeps all 500 collateral,
the attacker receives none, and the victim's approval to Magnetar is untouched. Honest users who
pass a whitelisted helper are unaffected.

**Provenance.** This is the finding's recommended mitigation ("check the helper contract against a
whitelist", [Code4rena issue #179](https://github.com/code-423n4/2024-02-tapioca-findings/issues/179)),
which Tapioca confirmed. No fix commit is linked from the finding, and the tapioca-periph repository
is no longer public, so the shipped code could not be checked. The check follows the pattern the
finding quotes from Tapioca's own `MagnetarMintCommonModule`
(`if (!cluster.isWhitelisted(0, marketHelper)) revert Magnetar_TargetNotWhitelisted(marketHelper);`),
written as a `require` like the reduction's existing `bigBang` check. The reduction leaves out the
real function's `_checkSender(data.user)`. That check is separate from this finding, and the patch
does not add it.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/32313-h-02-missing-check-on-helper-contract-allows-arbitrary-actio.sol](patch/src/test/32313-h-02-missing-check-on-helper-contract-allows-arbitrary-actio.sol);
[test/32313-h-02-missing-check-on-helper-contract-allows-arbitrary-actio_patch.sol](test/32313-h-02-missing-check-on-helper-contract-allows-arbitrary-actio_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_malicious_helper_steals_victim_collateral` (control, original code) | PASS: victim's 500 collateral moved to the attacker |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Magnetar_TargetNotWhitelisted(marketHelper)`; victim keeps 500, attacker 0, approval unchanged |
| `test_patched_whitelistedHelperRemovesOwnCollateral` (functionality) | PASS: with a whitelisted honest helper a user removes 40 of their 100 collateral through Magnetar; the 40 approval is spent |
| `test_patched_unwhitelistedHelperRejected` (functionality) | PASS: the same honest helper is rejected while it is not whitelisted; collateral untouched |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the new helper check in
`exitPositionAndRemoveCollateral`, where the call reverts.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/32313-h-02-missing-check-on-helper-contract-allows-arbitrary-actio.md)
- [Code4rena report](https://code4rena.com/reports/2024-02-tapioca)
- Reduced from: `Tapioca-DAO/tapioca-periph MagnetarOptionModule.exitPositionAndRemoveCollateral`
