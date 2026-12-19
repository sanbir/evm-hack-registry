# Streaming — arbitraryCall lets compromised gov drain user allowances

> **Vulnerability classes:** vuln/access-control/dangerous-call · vuln/approval/leftover-allowance

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/42395-h-04-improper-implementation-of-arbitrarycall-allows-protoco_exp.sol](test/42395-h-04-improper-implementation-of-arbitrarycall-allows-protoco_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/42395-h-04-improper-implementation-of-arbitrarycall-allows-protoco.md -->
<!-- date: 2021-11 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/governance` · `platform/code4rena` · `severity/high` · genome: `missing-modifier` · `direct-drain` · `access-roles`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — After an incentive is claimed, incentives[token]==0 so compromised governance can arbitraryCall the token with transferFrom and steal leftover allowances |
| **Protocol** | Streaming Protocol |
| **Finding** | Code4rena — Streaming Protocol, 2021-11 · #42395 |
| **Report** | [2021-11-streaming](https://code4rena.com/reports/2021-11-streaming) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/42395-h-04-improper-implementation-of-arbitrarycall-allows-protoco.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

After an incentive is claimed, incentives[token]==0 so compromised governance can arbitraryCall the token with transferFrom and steal leftover allowances

See the vulnerable line marked `// @> VULN` in `test/42395-h-04-improper-implementation-of-arbitrarycall-allows-protoco.sol` and the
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

After an incentive is claimed, incentives[token]==0 so compromised governance can arbitraryCall the token with transferFrom and steal leftover allowances

---

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/42395-h-04-improper-implementation-of-arbitrarycall-allows-protoco.md)
- [Code4rena report](https://code4rena.com/reports/2021-11-streaming)
- Reduced source: synthetic reconstruction of the blamed functions from the contest repo (see finding for verbatim snippets).

## Fix

**Reject arbitraryCall to any token that was ever an incentive.** `createIncentive` now sets `isIncentiveToken[token] = true` and never clears it. `arbitraryCall` requires `!isIncentiveToken[who]`, so a claimed incentive token cannot be called even after `incentives[token]` returns to 0. The `incentives` mapping, storage of the existing fields, and the external interface are otherwise unchanged; the new mapping is appended after `locked`.

```diff
     bool private locked;
+    mapping(address => bool) public isIncentiveToken; // FIX: stays true after claim
...
         incentives[incentiveToken] += amt;
+        isIncentiveToken[incentiveToken] = true;
...
-        require(incentives[who] == 0, "inc");
+        require(!isIncentiveToken[who], "inc");
```

**Why it stops the exploit.** After `claimIncentive`, `incentives[USDC]` is 0, which is why the original check passed. The flag set at `createIncentive` is still true, so `arbitraryCall(USDC, transferFrom(...))` reverts with `inc` before `who.call`. Alice keeps her residual 5000e6 USDC and the attacker receives 0.

**Provenance.** Code4rena H-04 recommends this permanent `isIncentiveToken` mapping ([report](https://code4rena.com/reports/2021-11-streaming)). Locke shipped the same idea as `Incentive.flag`, never cleared on claim ([LockeProtocol/Locke commit 23c13f2](https://github.com/LockeProtocol/Locke/commit/23c13f263c005d4e3e3e729509cffc7cf117b01c)). That first commit only enforced the flag until `endStream + 30 days`, and later revisions also banned the `transferFrom` selector. This reduction has no `endStream`, and a 30-day window would leave the leftover-allowance drain open, so the patch keeps the flag check permanent. The `incentives` getter stays `uint256` so the PoC's `Exploit` still compiles.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/42395-h-04-improper-implementation-of-arbitrarycall-allows-protoco.sol](patch/src/test/42395-h-04-improper-implementation-of-arbitrarycall-allows-protoco.sol); [test/42395-h-04-improper-implementation-of-arbitrarycall-allows-protoco_patch.sol](test/42395-h-04-improper-implementation-of-arbitrarycall-allows-protoco_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: attacker received Alice's residual 5000e6 USDC; Alice drained |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `inc`; Alice keeps 5000e6, attacker holds 0 |
| `test_patched_incentiveAndAirdropCallStillWork` (functionality) | PASS: create and claim incentive still work; gov can `arbitraryCall` a non-incentive airdrop; USDC stays blocked |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed Locke. "Go to the fix" stops on the `isIncentiveToken` check that now reverts.

