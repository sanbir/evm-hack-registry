# ZeroLend — Missing access control in afterLockUpdate

> **Vulnerability classes:** access-roles · reward-theft · reward-accounting

> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork.
> [output.txt](output.txt) · [test/40821-…sol](test/40821-missing-accesscontrol-in-afterlockupdate-cantina-none-zerole.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/40821-missing-accesscontrol-in-afterlockupdate-cantina-none-zerole.md -->
<!-- date: 2024-01 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/cantina` · `severity/high` · `sector/lending` · genome: `reward-calculation` · `variant` · `reward-theft` · `access-roles` · `reward-accounting`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — non-lockers register reward weight and drain emissions |
| **Protocol** | ZeroLend — `ZLRewardsController.afterLockUpdate` |
| **Vulnerable code** | `afterLockUpdate` external with no `onlyZeroLocker` |
| **Bug class** | Missing access control on balance registration |
| **Finding** | Cantina — ZeroLend, Jan 2024 · #40821 · reporter **Sujith Somraaj** |
| **Report** | [cantina_competition_zerolend_jan2024.pdf](https://cdn.cantina.xyz/reports/cantina_competition_zerolend_jan2024.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/40821-missing-accesscontrol-in-afterlockupdate-cantina-none-zerole.md) |
| **Fix** | `onlyZeroLocker` modifier |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `afterLockUpdate` is intended to be called only by `ZeroLocker` after lock changes.
2. It is `external` with no caller restriction.
3. Anyone holding pool tokens can self-register a reward weight.
4. Emissions accrue and are claimed without ever locking.

## Diagrams

```mermaid
flowchart TD
  A["Attacker holds pool tokens"] --> B["afterLockUpdate attacker"]
  B --> C["registered balance = token balance"]
  C --> D["fundRewards emissions"]
  D --> E["attacker claimAll rewards"]
  E --> F["locker never called"]
```

## Impact

Reward emissions meant for locked stake (or authorized balance hooks) can be drained by unauthorized self-registration — matching the competition harness that registered users via a naked `afterLockUpdate` call.

## Sources

- [AuditVault #40821](https://github.com/Auditware/AuditVault/blob/main/findings/40821-missing-accesscontrol-in-afterlockupdate-cantina-none-zerole.md)
- [Cantina ZeroLend Jan 2024](https://cdn.cantina.xyz/reports/cantina_competition_zerolend_jan2024.pdf)
- Finding quotes `ZLRewardsController.sol#L588-L590`

## Fix

**Allow only ZeroLocker to call afterLockUpdate.** `afterLockUpdate` now carries the `onlyZeroLocker` modifier: `msg.sender` must be the locker already stored on the controller. The function's arguments, the storage layout, and the rest of the contract are unchanged.

```diff
+    modifier onlyZeroLocker() {
+        require(msg.sender == address(locker), "Unauthorized: caller is not ZeroLocker");
+        _;
+    }
+
     /// @notice Update a user's registered balance after lock changes.
-    ///         MUST only be callable by ZeroLocker — missing in vulnerable code.
-    function afterLockUpdate(address _user) external {
-        // FIX: require(msg.sender == address(locker), "Unauthorized");
-        _updateRegisteredBalance(_user); // @> VULN: missing onlyZeroLocker — any caller can register balances
+    ///         Only ZeroLocker may call this.
+    function afterLockUpdate(address _user) external onlyZeroLocker {
+        _updateRegisteredBalance(_user);
     }
```

**Why it stops the exploit.** The attack calls `afterLockUpdate` from the attacker contract, which is not `ZeroLocker`. The new require reverts with `Unauthorized: caller is not ZeroLocker` before any reward weight is written. The attacker stays unregistered (`userInfo` amount 0, `totalRegistered` 0) and the controller keeps all 50 RWD. `ZeroLocker.notifyLock` still registers a holder's pool-token balance, and that holder can claim the emission.

**Provenance.** This is the check in Cantina ZeroLend incentive-contracts §3.1.6 ([report](https://cdn.cantina.xyz/reports/cantina_competition_zerolend_jan2024.pdf)): `onlyZeroLocker` with `require(msg.sender == address(locker), "Unauthorized: caller is not ZeroLocker")`. The competition snapshot leaves `afterLockUpdate` unguarded, and the report records no sponsor fix commit. Radiant's `ChefIncentivesController` checks `msg.sender == mfd` instead; this reduced model has a locker and no multi-fee distributor, so the patch follows the report.

**Verified with Foundry.** The patched copy is
[patch/src/test/40821-missing-accesscontrol-in-afterlockupdate-cantina-none-zerole.sol](patch/src/test/40821-missing-accesscontrol-in-afterlockupdate-cantina-none-zerole.sol);
[test/40821-missing-accesscontrol-in-afterlockupdate-cantina-none-zerole_patch.sol](test/40821-missing-accesscontrol-in-afterlockupdate-cantina-none-zerole_patch.sol)
runs the same `Exploit` against it. The control is the PoC's own `test_exploit`.

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/40821-missing-accesscontrol-in-afterlockupdate-cantina-none-zerole_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: attacker registers 100 POOL without a lock and claims 50 RWD |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Unauthorized: caller is not ZeroLocker`; registered weight stays 0 and the controller keeps 50 RWD |
| `test_patched_lockerRegistersStakeAndUserClaims` (functionality) | PASS: a direct call reverts; `notifyLock` registers 100 POOL and the holder claims 50 RWD |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed controller. "Go to the fix" stops on the `onlyZeroLocker` require that reverts.

