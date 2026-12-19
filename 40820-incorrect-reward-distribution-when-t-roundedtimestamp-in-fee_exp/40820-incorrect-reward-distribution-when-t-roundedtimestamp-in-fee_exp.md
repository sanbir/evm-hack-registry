# ZeroLend — Incorrect reward distribution when t == roundedTimestamp

> **Vulnerability classes:** reward-calculation · reward-theft · reward-accounting

> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork.
> [output.txt](output.txt) · [test/40820-…sol](test/40820-incorrect-reward-distribution-when-t-roundedtimestamp-in-fee.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/40820-incorrect-reward-distribution-when-t-roundedtimestamp-in-fee.md -->
<!-- date: 2024-01 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/cantina` · `severity/high` · `sector/token` · genome: `reward-calculation` · `variant` · `reward-theft` · `reward-accounting`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — late lockers overpaid (e.g. 3 instead of 0.75 of epoch rewards) via stale `veSupply` |
| **Protocol** | ZeroLend — `FeeDistributor._checkpointTotalSupply` |
| **Vulnerable code** | `if (t > roundedTimestamp) break;` (should be `>=`) |
| **Bug class** | Epoch-boundary off-by-one in week supply checkpoint |
| **Finding** | Cantina — ZeroLend, Jan 2024 · #40820 · reporter **0xarno** |
| **Report** | [cantina_competition_zerolend_jan2024.pdf](https://cdn.cantina.xyz/reports/cantina_competition_zerolend_jan2024.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/40820-incorrect-reward-distribution-when-t-roundedtimestamp-in-fee.md) |
| **Fix** | Break on `t >= roundedTimestamp` (do not write incomplete week) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. At an exact epoch boundary, `t == roundedTimestamp`.
2. The loop uses `>` so it still writes `veSupply[t]` from the current locker point.
3. Bob locks more after the checkpoint — real supply rises, week supply stays stale.
4. `claim = totalReward * balance / veSupply` overpays Bob 4x the honest share.

## Diagrams

```mermaid
flowchart TD
  A["Alice locks 100"] --> B["checkpoint at epoch boundary"]
  B --> C["veSupply week = 100 written"]
  C --> D["Bob locks 300 supply=400"]
  D --> E["Bob claim uses supply 100"]
  E --> F["Bob gets 3x reward vs honest 0.75"]
```

## Impact

Week-bound total-supply invariance breaks; reward accounting skews toward users who lock after a boundary checkpoint.

## Fix

**Do not write veSupply for the incomplete week.** `_checkpointTotalSupply` breaks when `t >= roundedTimestamp` instead of `t > roundedTimestamp`. That is the only change: the storage layout and the external interface stay as they are.

```diff
             // FIX: if (t >= roundedTimestamp) break;  (do not write incomplete week)
-            if (t > roundedTimestamp) { // @> VULN: `>` still writes veSupply when t == roundedTimestamp
+            if (t >= roundedTimestamp) { // FIX: do not write veSupply for the incomplete week
                 break;
```

**Why it stops the exploit.** Bob checkpoints at timestamp 0, where `timeCursor` and `roundedTimestamp` are both 0. The patched loop breaks before `veSupply[0]` is stored, so it stays 0 instead of Alice's 100 ether. `run()` requires `veSupply[0] == 100 ether` and reverts with `premature veSupply write`. The later lock and the 3 RWD claim are rolled back: Bob's reward balance stays 0 and the distributor still holds its 10 RWD. After the week has ended, a checkpoint records supply 400 ether, and Bob's claim on a 1 RWD pot is 0.75 RWD (300/400), not 3.

**Provenance.** Cantina's recommendation for ZeroLend `FeeDistributor` (Jan 2024, finding 3.1.5, reporter 0xarno) is this comparison: break on `t >= roundedTimestamp` so the open week is not written. The report is [cantina_competition_zerolend_jan2024.pdf](https://cdn.cantina.xyz/reports/cantina_competition_zerolend_jan2024.pdf). No later fix commit was found; the audited tree `zerolend/incentive-contracts` at `3fbcd817` is not a public repository. The patch applies that comparison to this reduction.

**Verified with Foundry.** The patched copy is
[patch/src/test/40820-incorrect-reward-distribution-when-t-roundedtimestamp-in-fee.sol](patch/src/test/40820-incorrect-reward-distribution-when-t-roundedtimestamp-in-fee.sol);
[test/40820-incorrect-reward-distribution-when-t-roundedtimestamp-in-fee_patch.sol](test/40820-incorrect-reward-distribution-when-t-roundedtimestamp-in-fee_patch.sol)
runs the same `Exploit` against it.

```bash
cd 40820-incorrect-reward-distribution-when-t-roundedtimestamp-in-fee_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: Bob is paid 3 ether |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `premature veSupply write`; Bob's RWD balance stays 0 and the distributor keeps 10 ether |
| `test_patched_completedWeekPaysHonestShare` (functionality) | PASS: the open week stays uncheckpointed; after the week ends `veSupply[0]` is 400 ether and Bob is paid 0.75 ether; a sole locker is paid the full 1 ether |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed distributor. "Go to the fix" stops on the `t >= roundedTimestamp` break that skips the open week.

## Sources

- [AuditVault #40820](https://github.com/Auditware/AuditVault/blob/main/findings/40820-incorrect-reward-distribution-when-t-roundedtimestamp-in-fee.md)
- [Cantina ZeroLend Jan 2024](https://cdn.cantina.xyz/reports/cantina_competition_zerolend_jan2024.pdf)
- Curve-style `FeeDistributor` reduction; sibling Class A #40818 merge inflation already shipped
