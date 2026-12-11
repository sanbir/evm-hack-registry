# Statusl — global MP cap broken on unstake causes permanent DoS

> **Vulnerability classes:** underflow · permanent · dos-resistance · integer-bounds · reward-accounting

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/65329-global-mp-cap-invariant-can-be-broken-on-unstake-causing-ari_exp.sol](test/65329-global-mp-cap-invariant-can-be-broken-on-unstake-causing-ari_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65329-global-mp-cap-invariant-can-be-broken-on-unstake-causing-ari.md -->
<!-- date: 2026-01 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/staking` · `platform/cyfrin` · `has/github` · `has/poc` · `severity/high` · `vuln/arithmetic/underflow` · `impact/dos/permanent` · genome: `underflow` · `permanent` · `dos-resistance` · `integer-bounds` · `reward-accounting` · `timestamp-dependence`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — permanent DoS of stake/unstake/rewards once time advances |
| **Protocol** | [Status Network / Statusl](https://github.com/status-im/status-network-monorepo) |
| **Vulnerable code** | `_unstake` global MP reduction + `_totalMP` clamp subtraction |
| **Bug class** | Broken invariant `totalMPAccrued <= totalMaxMP` → underflow |
| **Finding** | Cyfrin Statusl2 v2.0, 2026-01-05 · #65329 · Samuraii77 |
| **Report** | [Cyfrin report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-01-05-cyfrin-statusl2-v2.0.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/65329-global-mp-cap-invariant-can-be-broken-on-unstake-causing-ari.md) |
| **Status** | Fixed in `56a7b64` |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Protocol assumes `totalMPAccrued <= totalMaxMP`.
2. Unstake reduces accrued and max MP proportionally to the vault's local values.
3. An unsaturated vault at a globally saturated moment removes more max than accrued.
4. Invariant flips: `totalMPAccrued > totalMaxMP`.
5. `_totalMP` does `totalMaxMP - totalMPAccrued` and underflows → DoS.

---

## The vulnerable code

```solidity
totalMPAccrued -= _deltaMpTotal; // @> VULN: asymmetric with deltaMax
totalMaxMP     -= _deltaMpMax;
// ...
accruedMP = totalMaxMP - totalMPAccrued; // @> VULN: underflows when accrued > max
```

**Fix:** clamp early when `totalMPAccrued >= totalMaxMP` before subtracting.

---

## Root cause

Local vault MP gap (`maxMP > mpAccrued`) is projected onto global aggregates without preserving the global cap invariant.

---

## Preconditions

- Global MP at cap (`totalMPAccrued == totalMaxMP`).
- A vault that is not fully saturated unstakes.

---

## Attack walkthrough

1. Saturated vault B fills global accrued to the global max.
2. Unsaturated vault A unstakes fully.
3. `deltaMax > deltaTotal` → global accrued exceeds global max.
4. Next `updateGlobalState` after time advances reverts on underflow.

---

## Diagrams

```mermaid
flowchart TD
    CAP["totalMPAccrued == totalMaxMP"] --> UNS["unstake unsaturated vault"]
    UNS --> BRK["accrued > max"]
    BRK --> UPD["updateGlobalState"]
    UPD --> REV["underflow revert / DoS"]
```

---

## Impact

All flows calling `_updateGlobalState` (stake, unstake, lock, rewards) permanently revert once time moves — protocol-level liveness failure.

---

## Fix

**Drop the global MP accrual and stop adjusting the global MP aggregates on unstake.**
`_updateGlobalState()` no longer accrues global MP: `_totalMP()` and its
`totalMaxMP - totalMPAccrued` clamp are deleted. `unstake()` still reduces the vault's
`mpAccrued`, `maxMP`, `stakedBalance` and `totalStaked` pro rata, but no longer subtracts from
`totalMPAccrued` / `totalMaxMP`. The storage layout and the external interface are unchanged:
both variables and their getters stay. This follows the fix Status shipped
([3cf0d1f](https://github.com/status-im/status-network-monorepo/commit/3cf0d1f70),
[56a7b64](https://github.com/status-im/status-network-monorepo/commit/56a7b64a782150b2a87563621212b076e35f84f5)).

```diff
-    function _totalMP() internal view returns (uint256) {
-        if (totalStaked == 0) return totalMPAccrued;
-        uint256 elapsed = block.timestamp - lastMPUpdatedTime;
-        // simplified accrual rate: 1 MP per second per unit staked scale
-        uint256 accruedMP = elapsed * totalStaked / 1e18;
-        if (totalMPAccrued + accruedMP > totalMaxMP) {
-            // FIX: if (totalMPAccrued >= totalMaxMP) return totalMaxMP;
-            accruedMP = totalMaxMP - totalMPAccrued; // @> VULN: underflows when totalMPAccrued > totalMaxMP
-        }
-        return totalMPAccrued + accruedMP;
-    }
-
     function _updateGlobalState() internal {
-        totalMPAccrued = _totalMP();
+        // FIX: no global MP accrual any more: _totalMP() and its totalMaxMP - totalMPAccrued clamp are gone
         lastMPUpdatedTime = block.timestamp;
     }
 
         v.stakedBalance -= amount;
         totalStaked -= amount;
 
-        // Asymmetric global reduction - blamed propagation
-        totalMPAccrued -= _deltaMpTotal; // @> VULN: deltaMax > deltaTotal when vault unsaturated → can break totalMPAccrued <= totalMaxMP
-        totalMaxMP -= _deltaMpMax;
+        // FIX: totalMPAccrued / totalMaxMP are no longer adjusted here (the protocol removed both aggregates)
     }
```

**Why it stops the exploit.** The DoS needs two things: an unstake that pushes `totalMPAccrued`
above `totalMaxMP` (vault A: 10e18 accrued against a 100e18 cap, taking the globals from 200e18 /
200e18 to 190e18 / 100e18), and a global update that then computes `totalMaxMP - totalMPAccrued`.
With the fix neither happens. Unstaking A leaves both globals at 200e18, so the run's check that
the invariant broke reverts with `invariant not broken after unstake`. Replaying the steps by hand,
`updateGlobalState()` succeeds after the time advance, and it also succeeds from the exact
190e18 / 100e18 state that bricks the original code, because nothing subtracts the two any more.

**Provenance.** Cyfrin recommended clamping early in `_totalMP()` (return `totalMaxMP` when
`totalMPAccrued >= totalMaxMP`). Status chose a different fix: the global MP aggregates were only
used for tracking, so commit 3cf0d1f removed `totalMPAccrued`, `_updateGlobalMP()` and `_totalMP()`
(the underflowing clamp), and commit 56a7b64, which Cyfrin verified for this finding, removed
`totalMaxMP` and its updates in stake, lock and unstake. The patch applies the part of that change
on this PoC's code path. Deviations: the two state variables and their public getters stay
(storage layout, and the PoC's `Exploit` reads them), and the harness helpers `seedVault()` /
`setGlobals()`, which write the globals directly and have no counterpart in the real contract,
are unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65329-global-mp-cap-invariant-can-be-broken-on-unstake-causing-ari.sol](patch/src/test/65329-global-mp-cap-invariant-can-be-broken-on-unstake-causing-ari.sol);
[test/65329-global-mp-cap-invariant-can-be-broken-on-unstake-causing-ari_patch.sol](test/65329-global-mp-cap-invariant-can-be-broken-on-unstake-causing-ari_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: after unstaking A, `totalMPAccrued` 190e18 > `totalMaxMP` 100e18 and `updateGlobalState()` reverts |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `invariant not broken after unstake`; replayed by hand both globals stay 200e18, `updateGlobalState()` succeeds after 30 days and from the 190e18 / 100e18 state, and vault B can still unstake |
| `test_patched_unstakeAndGlobalUpdateStillWork` (functionality) | PASS: unstaking 40e18 of 100e18 leaves 60e18 staked, 6e18 accrued MP and a 60e18 cap; over-unstaking reverts with `bal`; the full unstake zeroes the vault; `updateGlobalState()` runs after a year and with nothing staked |

The file's `invariantBroken()` getter is also picked up by forge as an invariant test; it passes on
both copies; in the run above the fuzzer's 31,971 `updateGlobalState` calls reverted 0 times on the
patched copy and 30,695 times on the original.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed StakeManager. "Go to the fix" stops at the end of `unstake`, where the
global aggregates are no longer touched.

---

## Sources

- [AuditVault finding #65329](https://github.com/Auditware/AuditVault/blob/main/findings/65329-global-mp-cap-invariant-can-be-broken-on-unstake-causing-ari.md)
- [Cyfrin Statusl2 v2.0](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-01-05-cyfrin-statusl2-v2.0.md)
- Fix: [status-network-monorepo@56a7b64](https://github.com/status-im/status-network-monorepo/commit/56a7b64a782150b2a87563621212b076e35f84f5)
