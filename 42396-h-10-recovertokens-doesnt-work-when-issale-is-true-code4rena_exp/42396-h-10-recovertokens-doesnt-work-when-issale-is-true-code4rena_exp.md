# Streaming — recoverTokens broken after creatorClaimSoldTokens (isSale)

> **Vulnerability classes:** vuln/accounting/missing-state-update · vuln/loss-of-funds/locked-funds

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/42396-h-10-recovertokens-doesnt-work-when-issale-is-true-code4rena_exp.sol](test/42396-h-10-recovertokens-doesnt-work-when-issale-is-true-code4rena_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/42396-h-10-recovertokens-doesnt-work-when-issale-is-true-code4rena.md -->
<!-- date: 2021-11 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/token` · `platform/code4rena` · `severity/high` · genome: `wrong-condition` · `locked-funds`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — creatorClaimSoldTokens does not update redeemedDepositTokens, so recoverTokens underflows and excess deposit tokens are permanently locked |
| **Protocol** | Streaming Protocol |
| **Finding** | Code4rena — Streaming Protocol, 2021-11 · #42396 |
| **Report** | [2021-11-streaming](https://code4rena.com/reports/2021-11-streaming) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/42396-h-10-recovertokens-doesnt-work-when-issale-is-true-code4rena.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

creatorClaimSoldTokens does not update redeemedDepositTokens, so recoverTokens underflows and excess deposit tokens are permanently locked

See the vulnerable line marked `// @> VULN` in `test/42396-h-10-recovertokens-doesnt-work-when-issale-is-true-code4rena.sol` and the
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

creatorClaimSoldTokens does not update redeemedDepositTokens, so recoverTokens underflows and excess deposit tokens are permanently locked

---

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/42396-h-10-recovertokens-doesnt-work-when-issale-is-true-code4rena.md)
- [Code4rena report](https://code4rena.com/reports/2021-11-streaming)
- Reduced source: synthetic reconstruction of the blamed functions from the contest repo (see finding for verbatim snippets).

## Fix

**Record the sale claim in redeemedDepositTokens.** `creatorClaimSoldTokens` now sets
`redeemedDepositTokens = amount` (with `amount = depositTokenAmount`) before it marks the
claim and transfers the sold deposits. Storage layout and the external interface are
unchanged. This is the accounting update Locke shipped
([commit 23c13f2](https://github.com/LockeProtocol/Locke/commit/23c13f263c005d4e3e3e729509cffc7cf117b01c)).

```diff
         uint256 amount = depositTokenAmount;
+        redeemedDepositTokens = amount;
         claimedDepositTokens = true;
```

**Why it stops the exploit.** After the sale claim the stream still holds 200 leftover
deposit tokens. The original `recoverTokens` formula
`balance - (depositTokenAmount - redeemedDepositTokens)` still subtracted 1000 because
`redeemedDepositTokens` stayed 0, so `200 - 1000` underflowed and the 200 stayed locked.
With the write, `redeemedDepositTokens` is 1000, the remaining liability is 0, and the
creator can recover the 200. The recorded run asserts `redeemedDepositTokens == 0` after
the claim; that check now reverts with `redeemed still 0` and rolls the claim back, so
the stream still holds the original 1200.

**Provenance.** H-10's recommended mitigation was to set `redeemedDepositTokens` to
`depositTokenAmount` in `creatorClaimSoldTokens`. Locke applied that assignment in the
2022-01-10 "codearena fixes" commit. The same commit also renamed `isSale` /
`creatorClaimSoldTokens` and subtracted `depositTokenFlashloanFeeAmount` in
`recoverTokens`; this patch keeps the PoC's names and applies only the
`redeemedDepositTokens` write.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/42396-h-10-recovertokens-doesnt-work-when-issale-is-true-code4rena.sol](patch/src/test/42396-h-10-recovertokens-doesnt-work-when-issale-is-true-code4rena.sol);
[test/42396-h-10-recovertokens-doesnt-work-when-issale-is-true-code4rena_patch.sol](test/42396-h-10-recovertokens-doesnt-work-when-issale-is-true-code4rena_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: after the sale claim, 200 excess deposit tokens stay in the stream |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `redeemed still 0`; stream still holds 1200, creator holds 0 |
| `test_patched_saleClaimThenRecoverExcess` (functionality) | PASS: sale claim pays 1000, `redeemedDepositTokens` is 1000, `recoverTokens` returns the 200 leftover |
| `test_patched_recoverExcessBeforeSaleClaim` (functionality) | PASS: before the claim, `recoverTokens` returns only the 200 excess and leaves the 1000 sold deposits |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed Locke. "Go to the fix" stops on the `redeemedDepositTokens = amount` write.
