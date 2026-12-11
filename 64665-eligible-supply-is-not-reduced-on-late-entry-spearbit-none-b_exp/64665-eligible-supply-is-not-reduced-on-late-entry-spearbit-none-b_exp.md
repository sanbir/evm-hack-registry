# Buck Labs: A late inflow disqualifies account A but leaves its 100-token balance in currentEligibleSu

> **Vulnerability classes:** vuln/locked-funds · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64665-eligible-supply-is-not-reduced-on-late-entry-spearbit-none-b.md -->

## Root cause

A late inflow disqualifies account A but leaves its 100-token balance in currentEligibleSupply, inflating globalEligibleUnits (the distribution denominator); eligible account C is under-paid by 550,000 reward tokens and 600,000 reward tokens are permanently locked (undistributed) in the RewardsEngine.

```solidity
        // ─── verbatim vulnerable block (RewardsEngine.sol#L1257-L1274) ───
        bool isLateEntry = (checkpointStart > 0 && now_ >= checkpointStart && now_ < epochEnd);
        if (isLateEntry) {
            s.eligible = false; // @> late entry marks the account ineligible but its prior eligible balance is NEVER subtracted from currentEligibleSupply
            s.lastAccrualTime = now_;
        } else {
```

## Why it's exploitable here

A late inflow disqualifies account A but leaves its 100-token balance in currentEligibleSupply, inflating globalEligibleUnits (the distribution denominator); eligible account C is under-paid by 550,000 reward tokens and 600,000 reward tokens are permanently locked (undistributed) in the RewardsEngine.

## Attack path

```mermaid
flowchart TD
  S0["Wire reward token"]
  S1["Accrual checkpoint entry point"]
  S2["Compute account elapsed time"]
  S3["Disqualify account, keep its supply"]
  S4["Branch for non-excluded accounts"]
  H["A late inflow disqualifies account A but leaves its 100-token balance "]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L90** — Wire reward token: Setup: constructor stores the reward token the engine later distributes.
2. **L106** — Accrual checkpoint entry point: Permissionless checkpoint that updates per-account accrual and eligibility before distribution.
3. **L124** — Compute account elapsed time: Measures time since the account's last accrual to credit its pending reward units.
4. **L135** — Disqualify account, keep its supply: Root-cause bug: a late inflow flips the account ineligible but never subtracts its balance from `currentEligibleSupply`, inflating the reward denominator.
5. **L138** — Branch for non-excluded accounts: Only non-excluded accounts feed eligible supply — yet the balance just disqualified above is still being counted.
6. **L156** — Distribute over eligible units: Splits the reward across `globalEligibleUnits`; the inflated denominator underpays honest accounts and strands the rest.
7. **L171** — Update last accrual timestamp: Records the account's accrual time so the next checkpoint measures elapsed time from here.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 64665-eligible-supply-is-not-reduced-on-late-entry-spearbit-none-b_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A late inflow disqualifies account A but leaves its 100-token balance in currentEligibleSupply, inflating globalEligibleUnits (the distribut**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Track late inflows as non-earning instead of disqualifying the account.** On a late inflow
`_handleInflow` adds the tokens to a new per-account `lateInflow` field and leaves
`currentEligibleSupply` unchanged; the account stays eligible. Both accrual paths credit only the
earning balance, `balance - lateInflow` (`_earningBalance`). The new struct field is appended at
the end of `Account`; no state variable and no external function changes. This is the fix Buck
Labs shipped (commit `559b098`, now in
[buck-labs/buck-v2 `RewardsEngine.sol`](https://github.com/buck-labs/buck-v2/blob/master/src/rewards/RewardsEngine.sol)).

```diff
         bool excluded;
         uint256 lastAccrualTime;
         uint256 accruedUnits;
+        uint256 lateInflow; // FIX: tokens received after checkpointStart (non-earning this epoch)
     }
@@
         if (s.eligible && acctElapsed > 0) {
-            s.accruedUnits += s.balance * acctElapsed;
+            s.accruedUnits += _earningBalance(s) * acctElapsed; // FIX: late inflows do not earn
         }
@@
         bool isLateEntry = (checkpointStart > 0 && now_ >= checkpointStart && now_ < epochEnd);
         if (isLateEntry) {
-            s.eligible = false; // @> late entry marks the account ineligible but its prior eligible balance is NEVER subtracted from currentEligibleSupply
+            s.lateInflow += amount; // FIX: track the late tokens as non-earning; they are NOT added to currentEligibleSupply
+            // FIX: do not disqualify the account: its pre-checkpoint balance, already in currentEligibleSupply, keeps earning
+            if (!s.excluded && !s.eligible) {
+                s.eligible = true;
+            }
             s.lastAccrualTime = now_;
         } else {
@@
             if (s.eligible && e > 0) {
-                s.accruedUnits += s.balance * e;
+                s.accruedUnits += _earningBalance(s) * e; // FIX: late inflows do not earn
             }
@@
+
+    /// @dev FIX: the balance that earns this epoch = balance minus late inflows.
+    function _earningBalance(Account storage s) internal view returns (uint256 b) {
+        b = s.balance;
+        if (s.lateInflow > 0) {
+            b = b > s.lateInflow ? b - s.lateInflow : 0;
+        }
+    }
 }
```

**Why it stops the exploit.** The bug is a mismatch between the two sides of the reward split:
A's pre-checkpoint 100 tokens stay in `currentEligibleSupply` (the denominator) while A stops
accruing units (the numerator). With the fix both sides count the same balances: A's first 100
tokens stay in the supply and keep earning, and the late 100 is in neither. In the same run,
`globalEligibleUnits` is 220,000 units (1e18 token-seconds) and A and C accrue 110,000 each, so
the 1,320,000-token reward is paid out in full (660,000 each) and 0 stays in the engine. The
run's check that a remainder was stranded (`require(buggyStranded > 0 && ...)`) reverts with
`no stranded remainder` and no LOCKED-REWARD is marked to the sink.

**Provenance.** Spearbit recommended subtracting the account's eligible balance from
`currentEligibleSupply` before marking it ineligible; the PoC's `RewardsEngineFixed` control
models that. Buck Labs fixed it differently, and Spearbit verified the fix: late-entry
disqualification was removed, late inflows are tracked in `lateInflow` and never enter
`currentEligibleSupply`, and accrual uses the earning balance. The patch follows that shipped
fix. Under it A is not disqualified, so C's fair share in this scenario is 660,000, not the
1,210,000 the recommendation model pays; either way the denominator equals the units actually
earned and nothing is stranded. Commit `559b098` itself is not on GitHub (the public `buck-v2`
history is one squashed commit); the shipped logic is in `_handleInflow` and
`accruedUnitsThisEpoch`. The shipped code also resets `lateInflow` lazily per epoch
(`lateInflowEpoch`) and handles outflows; this PoC models a single epoch with no outflows, so
those parts are left out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64665-eligible-supply-is-not-reduced-on-late-entry-spearbit-none-b.sol](patch/src/test/64665-eligible-supply-is-not-reduced-on-late-entry-spearbit-none-b.sol);
[test/64665-eligible-supply-is-not-reduced-on-late-entry-spearbit-none-b_patch.sol](test/64665-eligible-supply-is-not-reduced-on-late-entry-spearbit-none-b_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_lateEntryInflatesDenominator_underpaysAndStrands` (control, original code) | PASS: C paid 660,000 vs 1,210,000 under the recommendation model, 600,000 reward tokens stranded in the engine |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `no stranded remainder`; replayed, denominator 220,000 = A 110,000 + C 110,000 units, all 1,320,000 paid (660,000 each), 0 stranded |
| `test_patched_lateNewcomerEarnsNothingAndNothingStrands` (functionality) | PASS: a 1,000-token late newcomer earns 0 and dilutes nobody; A and C split the full reward 3:1 (990,000 / 330,000) |
| `test_patched_preCheckpointInflowsEarnProRata` (functionality) | PASS: inflows before the checkpoint earn by balance and time (110,000 / 105,000 units, paid 1,100 / 1,050) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the late-entry branch that now
records `lateInflow` instead of disqualifying the account.
