# THORWallet — MergeTgt has no deposit cap vs TGT_TO_EXCHANGE — late claimers stuck

> **Vulnerability classes:** integer-bounds, known-pattern

> **Reproduction:** self-contained Foundry PoC (only `forge-std`) — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC: [test/55396-h-1-mergetgt-has-no-handling-if-tgttoexchange-is-exceeded-du_exp.sol](test/55396-h-1-mergetgt-has-no-handling-if-tgttoexchange-is-exceeded-du_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55396-h-1-mergetgt-has-no-handling-if-tgttoexchange-is-exceeded-du.md -->
<!-- date: 2025-02 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Over-subscribed TGT deposits leave late claimers unable to redeem TITN |
| **Protocol** | THORWallet |
| **Vulnerable code** | `MergeTgt` (see `@>` in synthetic) |
| **Finding** | Code4rena · #55396 |
| **Report** | [https://code4rena.com/reports/2025-02-thorwallet](https://code4rena.com/reports/2025-02-thorwallet) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/55396-h-1-mergetgt-has-no-handling-if-tgttoexchange-is-exceeded-du.md) |
| **Status** | Audit finding — reproduced as a standalone local PoC |
| **Compiler** | `^0.8.24` |

---

## TL;DR

MergeTgt has no deposit cap vs TGT_TO_EXCHANGE — late claimers stuck. Harm demonstrated: **Over-subscribed TGT deposits leave late claimers unable to redeem TITN**.

---

## The vulnerable code

See `test/55396-h-1-mergetgt-has-no-handling-if-tgttoexchange-is-exceeded-du.sol` — the blamed line is marked `// @> VULN`.

---

## Root cause

See the synthetic header comment and the AuditVault finding for the full root-cause write-up. The Playground preserves the vulnerable line verbatim and asserts the concrete harm in `Exploit.run()`.

## Attack walkthrough

1. Deploy the reduced vulnerable system (CREATE order: MockERC20(TGT), MockERC20(TITN), MergeTgt, UserActor1, UserActor2).
2. Seed the preconditions from the finding (approvals, balances, whitelist).
3. Execute the attack path; the `@>` line runs.
4. `require(...)` asserts the harm.

## Diagrams

```mermaid
flowchart TD
    A["Attacker / user drives entrypoint"] --> B["Vulnerable contract path"]
    B --> C["@> VULN line executes"]
    C --> D["Harm: Over-subscribed TGT deposits leave late claimers unable to r"]
```

## Impact

Over-subscribed TGT deposits leave late claimers unable to redeem TITN

## Taxonomy

- integer-bounds, known-pattern

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/55396-h-1-mergetgt-has-no-handling-if-tgttoexchange-is-exceeded-du.md)
- [Code4rena report](https://code4rena.com/reports/2025-02-thorwallet)
- Reduced from: `code-423n4/2025-02-thorwallet contracts/MergeTgt.sol onTokenTransfer`

## Fix

**Reject TGT deposits that would pass `TGT_TO_EXCHANGE`.** `_onTokenTransfer` now tracks `totalTgtDeposited` and reverts with `TGTExceeded` when the new amount would push that total past `TGT_TO_EXCHANGE`. It also reverts with `MaxLimitExceeded` when the quoted TITN would pass the TITN the contract holds. Storage only gains the appended `totalTgtDeposited` counter. `depositTgt`, `claimTitn`, and the quote formula stay the same. This is the fix THORWallet shipped in [PR #2](https://github.com/THORWallet/TGT-TITN-merge-contracts/pull/2).

```diff
 contract MergeTgt {
+    error TGTExceeded();
+    error MaxLimitExceeded();
+
     MockERC20 public immutable tgt;
     MockERC20 public immutable titn;

     uint256 public totalTitnClaimed;
+    uint256 public totalTgtDeposited;

     function _onTokenTransfer(address from, uint256 amount) internal {
-        // FIX: require(tgt.balanceOf(address(this)) + amount <= TGT_TO_EXCHANGE)
-        uint256 titnOut = quoteTitn(amount); // @> VULN: no deposit cap vs TGT_TO_EXCHANGE
+        if (totalTgtDeposited + amount > TGT_TO_EXCHANGE) {
+            revert TGTExceeded();
+        }
+        uint256 titnOut = quoteTitn(amount);
+        if (totalTitnClaimable + titnOut > titn.balanceOf(address(this))) {
+            revert MaxLimitExceeded();
+        }
         claimableTitnPerUser[from] += titnOut;
         totalTitnClaimable += titnOut;
+        totalTgtDeposited += amount;
     }
```

**Why it stops the exploit.** `run()` still deposits user1's `578999999e18` TGT, which is `1e18` under the cap, so that deposit is recorded. User2's next `100e18` would make `totalTgtDeposited` `579000099e18`, which is `99e18` past `579000000e18`. The call reverts with `TGTExceeded` before that quote is booked. The revert rolls the whole `run()` back: MergeTgt still holds the `173700000e18` TITN reserve, both claimable balances stay `0`, and both users keep their TGT.

**Provenance.** THORWallet's mitigation PR adds both guards inside `onTokenTransfer`: commit `cfc06a9` checks the quoted TITN against `titn.balanceOf(address(this))`, and commit `a6f64ad` adds `totalTgtDeposited` and `TGTExceeded`, which is also the audit's recommended deposit cap. This reduction has no `withdrawRemainingTitn` and no 360-day window, so only those two deposit guards are applied, inside `_onTokenTransfer`. The comment that was in the vulnerable file checked `balanceOf + amount` after `transferFrom`, which would count the new amount twice; the patch uses the shipped counter instead.

**Verified with Foundry.** The patched copy is [patch/src/test/55396-h-1-mergetgt-has-no-handling-if-tgttoexchange-is-exceeded-du.sol](patch/src/test/55396-h-1-mergetgt-has-no-handling-if-tgttoexchange-is-exceeded-du.sol). [test/55396-h-1-mergetgt-has-no-handling-if-tgttoexchange-is-exceeded-du_patch.sol](test/55396-h-1-mergetgt-has-no-handling-if-tgttoexchange-is-exceeded-du_patch.sol) runs the same `Exploit` against it. The control is the PoC's own test.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_late_claimer_cannot_claim_when_tgt_exceeds_cap` (control, original code) | PASS: user2 receives TITN, user1 receives none, user1's claimable stays booked, and MergeTgt holds `U1_TGT + U2_TGT` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `TGTExceeded`; TITN reserve stays `173700000e18`, claimable stays `0`, both users keep their TGT |
| `test_patched_fullCapDepositClaimsAllTitn` (functionality) | PASS: a deposit of exactly `579000000e18` TGT claims `173700000e18` TITN; one extra wei reverts with `TGTExceeded` and the in-cap deposit stays claimable |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same deposits against the fixed contract. "Go to the fix" stops on the `revert TGTExceeded()` that rejects user2's deposit.
