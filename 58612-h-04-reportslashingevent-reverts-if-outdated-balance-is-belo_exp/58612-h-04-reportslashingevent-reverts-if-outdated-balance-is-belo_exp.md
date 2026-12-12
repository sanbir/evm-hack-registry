# Kinetiq: `reportSlashingEvent` reverts when the stale balance is below the slash amount

> **Vulnerability classes:** vuln/logic · vuln/dos
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the slashing loop of `OracleManager.generatePerformance` and the guard in `ValidatorManager.reportSlashingEvent` are reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Kinetiq-security-review_2025-02-26.md -->

## Root cause

In `ValidatorManager.reportSlashingEvent`, the newly-reported slash `amount` is checked against the validator's **stale, previously-reported** `val.balance` rather than its real, up-to-date balance. Because `val.balance` is only refreshed by the oracle's periodic update, it lags the validator's real balance between rounds — so a legitimate slash can exceed the stored value and revert. The vulnerable code, reproduced verbatim:

```solidity
    function reportSlashingEvent(address validator, uint256 amount)
       // ...
    {
        require(amount > 0, "Invalid slash amount");

        Validator storage val = _validators[_validatorIndexes.get(validator)];
@>        require(val.balance >= amount, "Insufficient stake for slashing");

        // Update balances
        unchecked {
            // These operations cannot overflow:
            // - val.balance >= amount (checked above)
            // - totalBalance >= val.balance (invariant maintained by the contract)
            val.balance -= amount;
            totalBalance -= amount;
        }

       // ...
    }
```

`generatePerformance` calls `reportSlashingEvent` inside its per-validator loop, so a single reverting validator reverts the **entire** hourly oracle update — not just that validator's slash.

## Why it's exploitable here

Following the finding's own worked example:

1. At time `T`, valA's last-reported balance is `100`. Its real balance then grows to `500` before the next oracle round, but the stored `val.balance` still reads `100`.
2. The oracle round averages an accumulated slash of `110` for valA (previously `0`), so `newSlashAmount = 110 - 0 = 110`.
3. `generatePerformance` loops the validators and calls `reportSlashingEvent(valA, 110)`. The guard evaluates `require(100 >= 110)` — false — and reverts with `"Insufficient stake for slashing"`.
4. That revert propagates out of the loop, so the whole hourly `generatePerformance` batch reverts. No validator's stats or `totalBalance` update lands until the condition happens to clear — a protocol-wide oracle-update DoS, most likely in the first days after a validator is activated.

The slash of `110` was never invalid — valA's real balance was `500`. Only the comparison against the stale `100` makes it revert.

## Attack path

```mermaid
flowchart TD
  S0["Marker token for the lost slash"]
  S1["Harm is the bricked hourly update"]
  S2["Register validator with stale balance"]
  S3["Slash passes the zero-amount guard"]
  S4["Stale balance reverts the slash"]
  H["Hourly generatePerformance reverts — protocol-wide oracle-update DoS"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `ValidatorM…`:

1. **L60** — Marker token for the lost slash: Setup: A minimal marker token stands in for the slashing amount that can never be recorded, giving this liveness bug a measurable on-chain harm.
2. **L63** — Harm is the bricked hourly update: Setup: The surfaced harm is the bricked hourly generatePerformance update, which halts slash accounting for every validator once a single revert fires.
3. **L119** — Register validator with stale balance: Setup: addValidator records valA with its stale last-reported balance of 100e18 and raises totalBalance, mirroring the staking that funds a validator.
4. **L130** — Slash passes the zero-amount guard: reportSlashingEvent's first require rejects only a zero slash, so valA's averaged 110e18 slash clears this guard and reaches the balance check.
5. **L133** — Stale balance reverts the slash: Root cause: require(val.balance >= amount) checks the 110e18 slash against valA's STALE stored 100e18 instead of its real 500e18, so it reverts.
6. **L144** — Slash event never emitted: The SlashingReported emit that would finalize the accounting is never reached, because the prior require reverts and unwinds the entire call.
7. **L153** — Oracle batches every validator: Setup: OracleManager.generatePerformance loops all validators and calls reportSlashingEvent inside the loop, so one revert dooms the whole hourly batch.
8. **L171** — Previously-accounted slash is zero: Setup: prevSlash holds the previously-accounted slash; with prevSlash=0 the averaged 110e18 becomes the full newSlashAmount fed to the reverting check.

## Fix

**Record the slash without checking it against the stale stored balance.**
`reportSlashingEvent` no longer requires `val.balance >= amount` and no longer subtracts the
slash from `val.balance` and `totalBalance`. It adds the slash to two new totals,
`totalSlashing` and `validatorSlashing[validator]`, the way rewards are recorded. The
zero-amount check, the unknown-validator revert and the oracle-manager-only access stay. The two
new state variables are declared after the last existing one, so the storage layout is kept, and
no existing function signature changes. This is the shape Kinetiq shipped: its later public
`ValidatorManager` ([Code4rena 2025-04 snapshot, L427-L438](https://github.com/code-423n4/2025-04-kinetiq/blob/a3913ca2b9d021df45a428e0185ee4f4f45509ae/src/ValidatorManager.sol#L427-L438))
only adds the amount to `totalSlashing` and `validatorSlashing`.

```diff
         require(amount > 0, "Invalid slash amount");
 
-        Validator storage val = _validators[_validatorIndexes.get(validator)];
-        require(val.balance >= amount, "Insufficient stake for slashing"); // @> VULN: compares the new slash against the STALE previously-reported val.balance; when the real balance has grown past the stored one this reverts, and (called inside generatePerformance's loop) reverts the whole hourly oracle update -> DoS
-
-        // Update balances
-        unchecked {
-            // These operations cannot overflow:
-            // - val.balance >= amount (checked above)
-            // - totalBalance >= val.balance (invariant maintained by the contract)
-            val.balance -= amount;
-            totalBalance -= amount;
-        }
+        _validatorIndexes.get(validator); // unknown validators still revert
+        // FIX: no comparison with the stale stored val.balance (the oracle's balance
+        // report refreshes it); the slash is recorded the way rewards are.
+        totalSlashing += amount;
+        validatorSlashing[validator] += amount;
 
         emit SlashingReported(validator, amount);
     }
 // ...
     function balanceOfValidator(address validator) external view returns (uint256) {
         return _validators[_validatorIndexes.get(validator)].balance;
     }
+
+    // FIX: slashing totals, appended after the last state variable (layout kept)
+    uint256 public totalSlashing;
+    mapping(address => uint256) public validatorSlashing;
 }
```

**Why it stops the exploit.** The DoS needs `reportSlashingEvent(valA, 110e18)` to revert inside
`generatePerformance`'s loop, because valA's stored balance is a stale 100e18. On the original
code `require(100e18 >= 110e18)` reverts with `Insufficient stake for slashing` and the whole
hourly update reverts. On the patched code there is no such comparison: the 110e18 slash is
booked in `totalSlashing` and `validatorSlashing[valA]`, and `generatePerformance` returns
`true`. The PoC's own check that the update was bricked then fails, so `run()` reverts with
`no DoS: generatePerformance did not revert` and no unrecordable slash is marked at the sink.

**Provenance.** Pashov's recommendation was to handle slashing like rewards, or to compare the
slash with the validator's up-to-date balance. The report names a fixes commit
(`kinetiq-research/lst` 48cfade), but that repository is not public. Kinetiq's later public code,
the Code4rena 2025-04 audit snapshot linked above, shows the first option: `reportSlashingEvent`
only records the amount, and the validator's stored balance is overwritten with the oracle's
reported balance in `updateValidatorPerformance`. The patch applies that change to the PoC's
`ValidatorManager`. The PoC has no balance report, so `val.balance` and `totalBalance` stay as
stored. The real contract's `validatorActive` check is modelled by the existing
unknown-validator lookup.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58612-h-04-reportslashingevent-reverts-if-outdated-balance-is-belo.sol](patch/src/test/58612-h-04-reportslashingevent-reverts-if-outdated-balance-is-belo.sol);
[test/58612-h-04-reportslashingevent-reverts-if-outdated-balance-is-belo_patch.sol](test/58612-h-04-reportslashingevent-reverts-if-outdated-balance-is-belo_patch.sol)
runs the same `Exploit` against it.

```bash
cd 58612-h-04-reportslashingevent-reverts-if-outdated-balance-is-belo_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_slashingRevertBricksGeneratePerformance` (control, original code) | PASS: stale stored balance 100e18, slash 110e18, `generatePerformance` reverts with `Insufficient stake for slashing`; 110e18 marked at the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `no DoS: generatePerformance did not revert`; 0 marked at the sink, no DoS recorded |
| `test_patched_generatePerformanceRecordsSlash` (hourly update works) | PASS: the update completes for both validators; valA 110e18 and valB 5e18 recorded (`totalSlashing` 115e18); a second round adds only valA's 40e18 increment (150e18, total 155e18) |
| `test_patched_guardsStillHold` (guards kept) | PASS: zero slash, unknown validator and non-oracle caller still revert; a valid 1e18 slash is recorded |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `ValidatorManager`. "Go to the fix" stops on the line in
`reportSlashingEvent` that now books the slash instead of reverting.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58612-h-04-reportslashingevent-reverts-if-outdated-balance-is-belo_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **stored balance 100, real balance 500, averaged slash 110 → `require(100 >= 110)` reverts, bricking the entire hourly `generatePerformance` update**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
