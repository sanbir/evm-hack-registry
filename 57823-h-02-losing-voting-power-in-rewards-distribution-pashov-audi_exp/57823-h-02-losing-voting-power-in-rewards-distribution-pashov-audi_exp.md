# Hyperstable — a perpetual lock scores zero voting power and is paid nothing

> **Vulnerability classes:** vuln/logic/reward-calculation

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/57823-h-02-losing-voting-power-in-rewards-distribution-pashov-audi_exp.sol](test/57823-h-02-losing-voting-power-in-rewards-distribution-pashov-audi_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57823-h-02-losing-voting-power-in-rewards-distribution-pashov-audi.md -->
<!-- date: 2025-03 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a perpetual lock of 1,000 is paid **0** and the other lock takes **1,000 PEG** |
| **Protocol** | Hyperstable `RewardsDistributor` |
| **Vulnerable code** | `bias - slope * time` on a lock stored as bias 0, slope 0 |
| **Bug class** | Perpetual locks are scored with the decaying-lock formula |
| **Finding** | Pashov Audit Group — Hyperstable, 19 March 2025 · id 57823 |
| **Report** | [Hyperstable security review](https://github.com/pashov/audits/blob/master/team/md/Hyperstable-security-review_2025-03-19.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57823-h-02-losing-voting-power-in-rewards-distribution-pashov-audi.md) |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`ve_for_at` is `bias - slope * time`. A perpetual lock is created with **bias = 0 and slope = 0**, so the result is 0 at every timestamp. An equal non-perpetual lock keeps bias equal to the locked amount.

A pot of **1,000 PEG** is split by that power. The perpetual claim transfers 0. The decaying lock is the whole denominator and receives **1,000**. A fair split of two equal locks is 500 each.

The 7 days are an argument to `ve_for_at`. `run()` does not warp.

## The vulnerable code

```solidity
function ve_for_at(uint256 tokenId, uint256 t) public view returns (uint256) {
    Point memory pt = points[tokenId];
    int256 bias = int256(pt.bias) - int256(pt.slope) * int256(t);
    // @> VULN: bias - slope * time is zero for a perpetual lock
    if (bias < 0) return 0;
    return uint256(bias);
}
```

The audit names this formula in `ve_for_at`, `_checkpoint_total_supply`, `_claim`, and `_claimable`. Perpetual locks are initialized with both terms at zero, so every one of those reads is zero.

## Root cause

A perpetual lock is a constant balance, not a decaying line. The distributor only knows the decaying point, and that point was stored as the zero point.

## Preconditions

- One lock is perpetual, bias 0, slope 0, escrow 1,000.
- One lock is a normal checkpoint with bias 1,000 and slope 0.
- The distributor holds 1,000 PEG.

## Attack walkthrough

1. Read the perpetual lock at t = 7 days. The formula returns 0.
2. Read the normal lock. The same formula returns 1,000.
3. Claim the perpetual id. The weight is 0, so the transfer is skipped.
4. Claim the normal id. It is the entire supply of power, so it is paid 1,000 PEG.

Control: voting power of a perpetual lock is the locked amount. Each claim pays 500.

## Diagrams

```mermaid
flowchart TD
  A["Perpetual lock stored as bias 0 slope 0"] --> B["ve_for_at returns 0"]
  B --> C["Decaying lock still has bias 1000"]
  C --> D["Perpetual claim transfers nothing"]
  D --> E["Decaying lock takes the 1000 PEG"]
```

## Impact

The perpetual locker escrowed the same **1,000** as the other locker and receives **0** of a **1,000 PEG** pot. The other locker is overpaid by **500**. The only workaround in the report is to convert the perpetual lock into a normal lock first.

## Remediation

If the lock is perpetual, return the locked balance as a constant voting power. Do not run `bias - slope * time` on a point that was deliberately stored as zeros.

## Fix

**Score a perpetual lock at its locked amount in ve_for_at.** `ve_for_at` returns
`lockedAmount[tokenId]` for a perpetual lock instead of running `bias - slope * time` on the zero
point the lock is stored with. Non-perpetual locks are still scored by their point. `claim` freezes
the distributor balance on the first claim and pays each id once from that snapshot, so both claims
on one distributor pay 500 and a repeat claim pays 0. The new snapshot state is private and appended.
Existing variables stay where they are, and no function signature changes.

```diff
     function ve_for_at(uint256 tokenId, uint256 t) public view returns (uint256) {
         Point memory pt = points[tokenId];
         int256 bias = int256(pt.bias) - int256(pt.slope) * int256(t);
-        // @> VULN: bias - slope * time is zero for a perpetual lock
+        if (perpetual[tokenId]) return lockedAmount[tokenId]; // FIX: a perpetual lock keeps its locked amount as constant power
         if (bias < 0) return 0;
         return uint256(bias);
     }

     function claim(uint256 tokenId, uint256 t) external returns (uint256 amount) {
+        if (claimed[tokenId]) return 0; // FIX: a repeat claim pays nothing
         uint256 power = ve_for_at(tokenId, t);
         uint256 total = ve_for_at(perpId, t) + ve_for_at(normalId, t);
-        uint256 pot = token.balanceOf(address(this));
-        if (total == 0 || pot == 0) return 0;
-        amount = pot * power / total;
+        if (!rewardSnapped) {
+            rewardSnapshot = token.balanceOf(address(this)); // FIX: freeze the pot before any payout
+            rewardSnapped = true;
+        }
+        if (total == 0 || rewardSnapshot == 0 || power == 0) return 0;
+        amount = rewardSnapshot * power / total;
+        claimed[tokenId] = true;
         if (amount > 0) token.transfer(ownerOf[tokenId], amount);
     }
```

**Why it stops the exploit.** `claim` takes both the claimant's power and the total from
`ve_for_at`, so the perpetual fix corrects both sides of the split, and the payout is taken from
the snapshotted pot. With the patch the perpetual lock scores 1000 at 7 days (and at any other
time), the same as the equal decaying lock. On one distributor both claims transfer 500 PEG and a
repeat claim transfers 0. The run's check that the perpetual lock scored 0
(`require(perpPower == 0, "perpetual power is 0")`) reverts and the whole run is rolled back: the
decaying locker holds 0 PEG instead of 1000, and the 1000 PEG pot stays in the distributor.

**Provenance.** Pashov's recommendation (H-02): handle perpetual locks in the distributor's power
and reward calculations. The report lists a fixes review commit (`f2cfa5c`) in
`hyperstable/contracts`, but that repository is not public, so the shipped code could not be read.
The patch implements the recommendation the way Velodrome v2 treats permanent locks: a constant
balance equal to the locked amount (its `VotingEscrow` stores it as `permanent` in each user point).
In the real contracts the same rule applies to every reader the report names (`ve_for_at`,
`_checkpoint_total_supply`, `_claim`, `_claimable`); in this PoC the power rule is `ve_for_at`,
and `claim` freezes the pot so both claims on one distributor pay 500.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57823-h-02-losing-voting-power-in-rewards-distribution-pashov-audi.sol](patch/src/test/57823-h-02-losing-voting-power-in-rewards-distribution-pashov-audi.sol);
[test/57823-h-02-losing-voting-power-in-rewards-distribution-pashov-audi_patch.sol](test/57823-h-02-losing-voting-power-in-rewards-distribution-pashov-audi_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_perpetual_lock_is_paid_zero` (control, original code) | PASS: perpetual power 0, perpetual claim 0, decaying lock paid the full 1000 PEG |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `perpetual power is 0`; decaying locker holds 0 PEG, pot keeps 1000; both locks then score 1000 and the perpetual claim pays 500 PEG |
| `test_patched_perpetualLockEarnsItsShare` (functionality) | PASS: perpetual power is 1000 at 0, 7 days and 4 years; on one distributor both claims pay 500, the pot ends at 0, and a repeat claim pays 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed distributor. "Go to the fix" stops on the line in `ve_for_at` that now
returns the perpetual lock's locked amount.

## Sources

- [AuditVault finding 57823](https://github.com/Auditware/AuditVault/blob/main/findings/57823-h-02-losing-voting-power-in-rewards-distribution-pashov-audi.md)
- [Pashov, Hyperstable, 19 March 2025](https://github.com/pashov/audits/blob/master/team/md/Hyperstable-security-review_2025-03-19.md)

### Taxonomy

- `vuln/logic/reward-calculation` · `vuln/logic/incorrect-calculation`
