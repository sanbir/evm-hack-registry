# Hyperstable — anyone can consume an emission epoch and the minter then mints 0

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55693-h-02-emissionschedulerepochemission-lacks-access-control-and.md -->
<!-- date: 2025-05 -->

## Key info

| | |
|---|---|
| **Protocol** | Hyperstable EmissionScheduler |
| **Finding** | 0x52, AuditVault 55693 |
| **Vulnerable code** | `EmissionScheduler.epochEmission` |
| **Harm** | A stranger's call writes `lastEpoch`. The minter's call then returns `(0, 0, 0)` and 200 tokens are not minted. `onlyMinter` reverts the stranger and the minter still mints 200. |
| **Chain** | local synthetic |

## TL;DR

`epochEmission` sets `lastEpoch = currentEpoch` and returns the epoch's emission. There is no caller check. The first call in an epoch returns `(peg - ve) * 2 / 10000`. With a peg supply of 1_000_000 and no ve supply that is 200. The stranger does not mint. The minter's later call sees `currentEpoch == lastEpoch` and returns `(0, 0, 0)`, so the epoch mints nothing. The scheduler that requires `msg.sender == minter` reverts the stranger, and the minter's call mints 200.

## The vulnerable code

```solidity
if (currentEpoch == lastEpoch) {
    return (0, 0, 0);
}
// @> VULN: any caller writes lastEpoch, so the minter's later call returns zero
lastEpoch = currentEpoch;
uint256 toEmit = (_pegSupply - _veSupply) * 2 / EMISSION_PRECISION;
```

The report's fix is `_onlyMinter` on this function. That check is present on the control scheduler.

## Root cause

`lastEpoch` is both the "already emitted" flag and a value any external caller can write. The mint path trusts the returned tuple, so a consumed epoch mints zero.

## Preconditions

`lastEpoch` has not yet been set to the current epoch. Peg supply is 1_000_000 tokens and ve supply is 0. `EMISSION_PRECISION` is 10000. The stranger is not the minter. No time travel is required. Both calls see the same `block.timestamp`.

## Attack walkthrough

1. The stranger calls `epochEmission(1_000_000 ether, 0)`. It returns 200 and writes `lastEpoch`.
2. No emission tokens are minted. The staker balance stays 0.
3. The minter calls the same function. It hits `currentEpoch == lastEpoch` and returns `(0, 0, 0)`.
4. The mint is 0.
5. On the gated scheduler the stranger's call reverts with `only minter`.
6. The minter's call there returns 200 and mints 200 to stakers.

## Diagrams

```mermaid
flowchart TD
    A["Stranger calls epochEmission"] --> B["VULN: lastEpoch becomes this epoch"]
    B --> C["Return value is 200 and nothing is minted"]
    C --> D["Minter calls and gets 0, 0, 0"]
    D --> E["Stakers receive nothing"]
    E --> F["onlyMinter reverts the stranger and the minter still mints 200"]
```

## Impact

Stakers receive 0 emission tokens for the epoch instead of 200. The 200 is not paid to the stranger either. It is simply not minted. The gated scheduler still pays the 200, so the loss is the missing caller check and not the emission formula.

## Remediation

Require `msg.sender == minter` before writing `lastEpoch`.

## Fix

**Restrict `epochEmission` to the minter.** `epochEmission` now calls `_onlyMinter` before it writes `lastEpoch`. A caller that is not `minter` reverts with `OnlyMinter`. Storage layout, the constructor, and the external interface are unchanged. The reduction's `gated` flag stays in storage and is no longer consulted. This is the fix Hyperstable shipped ([commit 7866674](https://github.com/hyperstable/contracts/commit/786667407e84ff76111aa0a8213b698f791f532d)): `_onlyMinter` on `EmissionScheduler#epochEmission`. The verified HyperEVM deployment at `0x0c063Cee3715737Eb6Ac6a45783b9323d05c6F1F` uses the same check and reverts `OnlyMinter` when `msg.sender != minter`.

```diff
     function epochEmission(uint256 _pegSupply, uint256 _veSupply) external returns (uint256, uint256, uint256) {
-        if (gated) {
-            require(msg.sender == minter, "only minter");
-        }
+        _onlyMinter();
         uint256 currentEpoch = _currentEpoch();
         if (currentEpoch == lastEpoch) {
             return (0, 0, 0);
         }
-        // @> VULN: any caller writes lastEpoch, so the minter's later call returns zero
         lastEpoch = currentEpoch;
         uint256 toEmit = (_pegSupply - _veSupply) * 2 / EMISSION_PRECISION;
         lastEpochEmission = toEmit;
         uint256 rebase = toEmit / 2;
         uint256 teamEmission = toEmit / 4;
         return (toEmit, rebase, teamEmission);
     }
+
+    function _onlyMinter() internal view {
+        if (msg.sender != minter) {
+            revert OnlyMinter();
+        }
+    }
```

**Why it stops the exploit.** The stranger's `epochEmission(1_000_000 ether, 0)` now hits `_onlyMinter` and reverts `OnlyMinter` before `lastEpoch` is written. `run()` reverts with it, `lastEpoch` stays at the sentinel, and no wiped-emission receipt is minted. The minter's later `pull` still returns 200 and mints 200 to stakers.

**Provenance.** Protocol fix in [hyperstable/contracts 7866674](https://github.com/hyperstable/contracts/commit/786667407e84ff76111aa0a8213b698f791f532d), recorded in the [0x52 fix review](https://github.com/hyperstable/audits/blob/main/2025/0x52/02-21/report.md). The contracts repository is private; the patch follows the verified deployed `EmissionScheduler`, which declares `error OnlyMinter()` and implements `_onlyMinter` as `if (msg.sender != minter) revert OnlyMinter()`. The reduction previously gated that check behind `gated`; the shipped contract always requires the minter.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/55693-h-02-emissionschedulerepochemission-lacks-access-control-and.sol](patch/src/test/55693-h-02-emissionschedulerepochemission-lacks-access-control-and.sol); [test/55693-h-02-emissionschedulerepochemission-lacks-access-control-and_patch.sol](test/55693-h-02-emissionschedulerepochemission-lacks-access-control-and_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_harm_and_control` (control, original code) | PASS: stranger call returns 200, minter mint is 0, gated scheduler still mints 200 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `OnlyMinter`; `lastEpoch` stays unset; the minter then mints 200 to stakers |
| `test_patched_minterStillSettlesEpoch` (honest minter path) | PASS: stranger call reverts; minter mints 200; a second call in the same epoch returns 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed scheduler. "Go to the fix" stops on the `OnlyMinter` revert inside `_onlyMinter`.

## How to reproduce

```bash
cd 55693-h-02-emissionschedulerepochemission-lacks-access-control-and_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55693-h-02-emissionschedulerepochemission-lacks-access-control-and.md
- 0x52 report: https://github.com/solodit/solodit_content/blob/main/reports/0x52/2025-05-02-Hyperstable.md
- EmissionScheduler: https://github.com/hyperstable/contracts/blob/35db5f2d3c8c1adac30758357fbbcfe55f0144a3/src/governance/EmissionScheduler.sol
