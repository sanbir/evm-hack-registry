# Megapot — LP pool cap may be exceeded on drawing settlement

> **Reproduction:** self-contained Foundry PoC (forge-std only) — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64142-h-03-lp-pool-cap-may-be-exceeded-on-drawing-settlement-code4.md -->
<!-- date: 2025-11 -->

**AuditVault taxonomy:** lang/solidity · platform/code4rena · severity/high · sector/prediction · genome: frozen-funds · wrong-state · integer-bounds

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — newLPValue exceeds governancePoolCap after a no-winner draw, breaking Pool Cap Compliance and enabling later ticket bit-vector overflow DoS |
| **Protocol** | Megapot |
| **Bug class** | processDrawingSettlement computes newLPValue without the same pool-cap clamp used on deposits |
| **Finding** | Code4rena h2134 (H-03) · #64142 |
| **Report** | https://code4rena.com/reports/2025-11-megapot |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/64142-h-03-lp-pool-cap-may-be-exceeded-on-drawing-settlement-code4.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

processDrawingSettlement computes newLPValue without the same pool-cap clamp used on deposits

**HARM:** newLPValue exceeds governancePoolCap after a no-winner draw, breaking Pool Cap Compliance and enabling later ticket bit-vector overflow DoS

---

## Root cause

processDrawingSettlement computes newLPValue without the same pool-cap clamp used on deposits

## Preconditions

Protocol-specific setup as described in the original finding (roles / managers / pending state in place).

## Attack walkthrough

See the synthetic `test/64142-h-03-lp-pool-cap-may-be-exceeded-on-drawing-settlement-code4.sol` and the Playground story beats. The `@> VULN` marker sits on the blamed executable line.

## Diagrams

```mermaid
flowchart TD
    A["LP at governancePoolCap"] --> B["No-winner draw with LP earnings"]
    B --> C["processDrawingSettlement"]
    C --> D{"newLPValue capped?"}
    D -->|"No - VULN"| E["newLPValue exceeds gov cap"]
    E --> F["bonusBallMax overflow risk / unfair betting"]
```

## Impact

newLPValue exceeds governancePoolCap after a no-winner draw, breaking Pool Cap Compliance and enabling later ticket bit-vector overflow DoS

## Fix

**Clamp the settled LP value to the pool cap the deposits obey.** `processDrawingSettlement()`
now caps `newLPValue` at `min(lpPoolCap, governancePoolCap)`, the same limit the deposit path
enforces. The post-draw value, the storage layout and the interface are unchanged, and no other
line moves.

```diff
         uint256 withdrawalsInUSDC = currentLP.pendingWithdrawals;
-        // FIX: newLPValue = min(postDrawLpValue + pendingDeposits - withdrawals, governancePoolCap)
-        //      and clamp against the calculated safe lpPoolCap as deposits do.
-        newLPValue = postDrawLpValue + currentLP.pendingDeposits - withdrawalsInUSDC; // @> VULN: uncapped newLPValue
+        uint256 poolCap = lpPoolCap < governancePoolCap ? lpPoolCap : governancePoolCap; // FIX: the cap deposits obey
+        uint256 uncappedLPValue = postDrawLpValue + currentLP.pendingDeposits - withdrawalsInUSDC;
+        newLPValue = uncappedLPValue > poolCap ? poolCap : uncappedLPValue; // FIX: settled LP value never exceeds the cap
         newAccumulator = 0;
```

**Why it stops the exploit.** The attack settles a no-winner draw while the pool sits at the
630,000 USDC cap, so the 30,000 USDC of ticket edge pushes the next drawing's LP value to
660,000. With the fix the settlement clamps that to 630,000, and drawing 2 starts at the cap
instead of above it. The exploit's `require(newLP > GOV_CAP)` then reverts with
`harm not demonstrated: pool cap not exceeded`. Settlements that stay at or below the cap are
unchanged.

**Provenance.** This is the Code4rena H-03 recommendation ("enforce the same cap to
`newLPValue` calculation", [report](https://code4rena.com/reports/2025-11-megapot)). Megapot's
later public code ([megapot-v2-public](https://github.com/coordinationlabs/megapot-v2-public))
took a different route. There, `processDrawingSettlement` is still uncapped and
`governancePoolCap` acts as a soft cap that LP profits may exceed. Deposits are checked against
a projected next-drawing pool, and `_setNewDrawingState` clamps `bonusballMax` to a
governance-set `bonusballHardCap`, which is validated so that `bonusballHardCap + normalBallMax <= 255`.
That clamp removes the ticket bit-vector overflow. It lives in `Jackpot`'s drawing
initialisation, which this reduction does not model, so it cannot be applied here. In the full
system a bare clamp would also leave the earnings above the cap in the contract without
crediting them to LPs. The reduction has no token balances, so this patch only shows the cap
being enforced.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64142-h-03-lp-pool-cap-may-be-exceeded-on-drawing-settlement-code4.sol](patch/src/test/64142-h-03-lp-pool-cap-may-be-exceeded-on-drawing-settlement-code4.sol);
[test/64142-h-03-lp-pool-cap-may-be-exceeded-on-drawing-settlement-code4_patch.sol](test/64142-h-03-lp-pool-cap-may-be-exceeded-on-drawing-settlement-code4_patch.sol)
runs the same `Exploit` against it.

```bash
cd evm-hack-registry/64142-h-03-lp-pool-cap-may-be-exceeded-on-drawing-settlement-code4_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `newLPValue` = 660,000 USDC, 30,000 above the 630,000 cap |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `harm not demonstrated: pool cap not exceeded`; replayed settlement gives 630,000, drawing 2 starts at the cap |
| `test_patched_settlementBelowCapUnchanged` (functionality) | PASS: 500,000 + 30,000 settles to 530,000; winnings and fees still subtract (514,000); reaching the cap exactly is allowed; a lower calculated cap (600,000) wins; only the Jackpot can settle |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed LP manager. "Go to the fix" stops on the line that clamps
`newLPValue` to the 630,000 USDC cap.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/64142-h-03-lp-pool-cap-may-be-exceeded-on-drawing-settlement-code4.md)
- Report: https://code4rena.com/reports/2025-11-megapot
- Reduced source provenance: github.com/code-423n4/2025-11-megapot@f0a7297 JackpotLPManager.sol
