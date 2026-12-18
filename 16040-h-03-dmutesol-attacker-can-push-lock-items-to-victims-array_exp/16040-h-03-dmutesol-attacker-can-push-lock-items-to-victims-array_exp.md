# Mute.Io — dMute: attacker can push lock items to victim's array

> **Reproduction:** self-contained Foundry PoC (forge-std only) — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/16040-h-03-dmutesol-attacker-can-push-lock-items-to-victims-array.md -->
<!-- date: 2023-03 -->

**AuditVault taxonomy:** lang/solidity · platform/code4rena · severity/high · sector/governance · genome: unbounded-loop · dos-resistance

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — inflated `_userLocks` makes `RedeemTo` OOG → MUTE permanently locked |
| **Protocol** | Mute.Io |
| **Bug class** | Permissionless `LockTo(to=victim)` + O(n) redeem/scan |
| **Finding** | Code4rena 2023-03-mute H-03 · #16040 |
| **Report** | https://code4rena.com/reports/2023-03-mute |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/16040-h-03-dmutesol-attacker-can-push-lock-items-to-victims-array.md) |
| **Status** | Audit finding — sample+extrapolate gas PoC |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

Anyone can `LockTo` dust for any address, inflating their lock array. `RedeemTo` iterates the entire array even when redeeming one index, so enough spam makes redeem exceed block gas (zkSync 12.5M / ETH 30M).

**HARM:** extrapolated redeem/scan gas exceeds block gas limits → permanent lock of victim MUTE.

---

## Root cause

No ACL on `LockTo` destination; redeem is O(array length).

## Preconditions

Negligible MUTE for dust locks; cheap gas on zkSync.

## Attack walkthrough

Spam SAMPLE locks → measure scan gas → extrapolate to REAL_N → require > block gas.

## Diagrams

```mermaid
flowchart TD
    A["Attacker LockTo dust for victim"] --> B["_userLocks victim grows"]
    B --> C["Victim RedeemTo one index"]
    C --> D["Full-array compact loop"]
    D --> E{"gas > block limit?"}
    E -->|Yes| F["Redeem OOG - MUTE stuck"]
```

## Impact

Locked MUTE cannot be redeemed; upstream bond/amplifier features unsafe.

## Fix

**Redeem only the requested locks instead of walking the whole lock array.** `RedeemTo` sorts
the caller's indexes and swap-and-pops just those locks, from the highest index down, so a
redeem costs O(indexes redeemed) rather than O(locks on the account). `GetUnderlyingTokens`
returns a running `_amounts` total kept by `LockTo` and `RedeemTo`. `LockTo` itself is
unchanged and still lets anyone lock for anyone (MuteBond and MuteAmplifier rely on that);
the external interface is the same and the new mapping is declared after the existing state.

```diff
         _userLocks[to].push(UserLockInfo(_amount, block.timestamp + _lock_time, tokens_to_mint)); // @> VULN: anyone can push lock entries for any `to` — no ACL
-        // FIX: require(to == msg.sender) or soft/hard per-user lock caps
+        _amounts[to] += _amount; // FIX: running total of locked MUTE, so GetUnderlyingTokens is O(1)
     }
@@
-        for (uint256 i; i < lock_index.length; i++) {
-            uint256 index = lock_index[i];
+        // FIX: sort the requested indexes and redeem them from the highest down, moving the
+        // last lock into each freed slot: O(indexes redeemed), not O(locks the account holds)
+        _sortStrictlyAscending(lock_index);
+        for (uint256 i = lock_index.length; i > 0; i--) {
+            uint256 index = lock_index[i - 1];
             UserLockInfo memory lock_info = _userLocks[msg.sender][index];
@@
-            _userLocks[msg.sender][index] = UserLockInfo(0, 0, 0);
+            _userLocks[msg.sender][index] = _userLocks[msg.sender][_userLocks[msg.sender].length - 1];
+            _userLocks[msg.sender].pop();
         }
 
         require(total_to_redeem > 0, "REDEEM");
         require(total_to_burn > 0, "BURN");
 
-        // Full-array compact — O(lock array length) even when redeeming 1 index
-        // (verbatim control flow from dMute.sol RedeemTo)
-        for (uint256 i = _userLocks[msg.sender].length; i > 0; i--) {
-            UserLockInfo memory lock_info = _userLocks[msg.sender][i - 1];
-            // recently redeemed lock, destroy it
-            if (lock_info.time == 0) {
-                _userLocks[msg.sender][i - 1] = _userLocks[msg.sender][_userLocks[msg.sender].length - 1];
-                _userLocks[msg.sender].pop();
-            } else {
-                // Touch storage like a full scan does when most slots are live
-                // (keeps gas/unit realistic vs finding's ~7M @ 1000 locks)
-                _userLocks[msg.sender][i - 1].amount = lock_info.amount;
-            }
-        }
-
+        _amounts[msg.sender] -= total_to_redeem; // FIX: keep the running total in step
         MuteToken.transfer(to, total_to_redeem);
@@
     function GetUnderlyingTokens(address account) public view returns (uint256 amount) {
-        for (uint256 i; i < _userLocks[account].length; i++) {
-            amount = amount + _userLocks[account][i].amount;
+        amount = _amounts[account]; // FIX: O(1), no walk over the lock array
+    }
+
+    /// @dev FIX: in-place insertion sort of the caller's own index list; rejects duplicates
+    /// (a repeated index would point at the lock swapped into the freed slot).
+    function _sortStrictlyAscending(uint256[] memory a) internal pure {
+        for (uint256 i = 1; i < a.length; i++) {
+            uint256 key = a[i];
+            uint256 j = i;
+            while (j > 0 && a[j - 1] > key) {
+                a[j] = a[j - 1];
+                j--;
+            }
+            a[j] = key;
         }
+        for (uint256 i = 1; i < a.length; i++) {
+            require(a[i] > a[i - 1], "DUP_INDEX");
+        }
     }
@@
+    mapping(address => uint256) public _amounts; // FIX: appended after `unlocked`; layout unchanged
 }
```

The PoC measures the redeem cost with `measureScanGas`, a probe in the reduced `dMute` that
copied the old full-array walk. In the patched file the probe copies the patched one-lock
redeem instead (read the lock, move the last lock into its slot, pop); see
[patch/fix.diff](patch/fix.diff) for that hunk.

**Why it stops the exploit.** The attack only works if redeeming one lock costs more for every
dust lock the attacker adds. On the original code the probe took 235,064 gas for 81 locks
(2,902 per lock), which the exploit scaled to 14.5M gas at 5,001 locks, above zkSync's 12.5M
block limit. On the patched code the same probe takes 1,975 gas whatever the array length; even
scaled linearly to 5,001 locks that is 120,024 gas, so `run()` reverts with
`DoS not demonstrated vs zkSync gas`. Against the real patched `RedeemTo`, a victim whose array
an attacker filled with 5,000 dust locks redeems their own 1000 MUTE lock for 109,384 gas.

**Provenance.** The fix follows the warden's recommended mitigation
([Code4rena issue #6](https://github.com/code-423n4/2023-03-mute-findings/issues/6), confirmed by
the sponsor). No fix commit, mitigation review or public post-audit `dMute` source was found.
The recommendation's sample code leaves the sort as a placeholder and, on redeem, adds
`total_to_redeem` to `_amounts` instead of subtracting it; the patch uses an insertion sort that
rejects repeated indexes (one would point at the lock moved into the freed slot) and subtracts.
The PoC's code comment suggests `require(to == msg.sender)`; that is not used, because the
reduction's attacker locks to itself and the real protocol needs third-party locks.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/16040-h-03-dmutesol-attacker-can-push-lock-items-to-victims-array.sol](patch/src/test/16040-h-03-dmutesol-attacker-can-push-lock-items-to-victims-array.sol);
[test/16040-h-03-dmutesol-attacker-can-push-lock-items-to-victims-array_patch.sol](test/16040-h-03-dmutesol-attacker-can-push-lock-items-to-victims-array_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 81 locks, probe 235,064 gas, extrapolated redeem above 12.5M (30,000,876 stored for the ETH limit) |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `DoS not demonstrated vs zkSync gas`; nothing recorded |
| `test_patched_victimRedeemsDespite5000SpamLocks` (real `RedeemTo`) | PASS: 5,001 locks on the victim, redeeming index 0 costs 109,384 gas and returns all 1000 MUTE; 5,000 locks and 500,000 wei MUTE left |
| `test_patched_redeemUnsortedIndexesAndTotals` (functionality) | PASS: unsorted `[2, 0]` redeems 40 MUTE, the still-locked 20 MUTE lock remains; locked and repeated indexes revert |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops in the gas probe, which now reads one
lock instead of walking all 81.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/16040-h-03-dmutesol-attacker-can-push-lock-items-to-victims-array.md)
- Report: https://code4rena.com/reports/2023-03-mute
- Reduced source provenance: github.com/code-423n4/2023-03-mute@4d8b13a contracts/dao/dMute.sol
