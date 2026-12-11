# Hyperstable — deposit_for rejects a perpetual lock

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/logic/missing-check · vuln/dos/frozen-funds

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/57822-h-01-faulty-deposit-for-check-pashov-audit-group-none-hypers_exp.sol](test/57822-h-01-faulty-deposit-for-check-pashov-audit-group-none-hypers_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57822-h-01-faulty-deposit-for-check-pashov-audit-group-none-hypers.md -->
<!-- date: 2025-03 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a perpetual lock is credited **0** of **100** ether, and the **100** ether stays in the distributor |
| **Protocol** | Hyperstable `vePeg.deposit_for` / `RewardsDistributor.claim` |
| **Vulnerable code** | `require(lock.end > block.timestamp)` while a perpetual lock stores `end = 0` |
| **Bug class** | The expiry check does not treat a perpetual lock as live |
| **Finding** | Pashov Audit Group — Hyperstable, 19 March 2025 · H-01 · id 57822 |
| **Report** | [Hyperstable-security-review_2025-03-19.md](https://github.com/pashov/audits/blob/master/team/md/Hyperstable-security-review_2025-03-19.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57822-h-01-faulty-deposit-for-check-pashov-audit-group-none-hypers.md) |
| **Status** | Reproduced here as a local synthetic of the audited check |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`claim` sends rewards into `deposit_for` when the lock is perpetual. `deposit_for` then requires `end > block.timestamp`. A perpetual lock is stored with `end = 0`, so the require fails. The lock amount stays **10** ether. The credited increase is **0**. The **100** ether reward remains pending in the distributor.

The fixed require is `end > block.timestamp || perpetuallyLocked`. The same claim adds **100** ether to that lock, and `perpetuallyLockedBalance` increases by **100** ether.

## The vulnerable code

```solidity
function deposit_for(uint256 tokenId, uint256 value) external {
    LockedBalance memory _locked = locked[tokenId];
    // @> VULN: perpetual locks keep end at 0, so this require rejects the reward deposit.
    require(_locked.end > block.timestamp || (allowPerpetual && _locked.perpetuallyLocked), "Cannot add to expired lock. Withdraw");
```

The audited line is `require(_locked.end > block.timestamp, "Cannot add to expired lock. Withdraw");`. The `allowPerpetual` flag is the control. It is false on the vulnerable ve.

## Root cause

`claim` and `deposit_for` disagree about what a live lock is. `claim` treats `perpetuallyLocked` as live. `deposit_for` treats `end == 0` as expired. Every reward deposit for a perpetual lock hits that require.

## Preconditions

- Token id 1 is perpetual: `end = 0`, `perpetuallyLocked = true`, locked amount **10** ether.
- **100** ether of rewards are pending for that id.
- `block.timestamp` is greater than 0, which it is on this block. No warp is used.

## Attack walkthrough

1. Fund the distributor with **100** ether. `pending[1]` becomes **100** ether.
2. `claim(1)` sees the perpetual flag and calls `deposit_for(1, 100 ether)`.
3. The require reverts. The low-level call returns false, so the claim's writes roll back.
4. The lock amount is still **10** ether. The credited delta is **0**. The distributor still holds **100** ether.

Control: the require accepts `perpetuallyLocked`. `claim` returns **100** ether, the lock amount becomes **110** ether, and `perpetuallyLockedBalance` is **100** ether.

## Diagrams

```mermaid
flowchart TD
  A["Perpetual lock stores end as 0 and holds 10 ether"] --> B["Distributor is funded with 100 ether of rewards"]
  B --> C["claim calls deposit_for because the lock is perpetual"]
  C --> D["deposit_for requires end greater than the block timestamp"]
  D --> E["The require reverts and the lock is credited 0"]
```

## Impact

The perpetual lock never receives its rewards. **100** ether stays in the distributor, and the lock's amount does not increase. The fixed check credits that same lock with **100** ether.

## Remediation

Accept `perpetuallyLocked` in `deposit_for`, and add the deposited value to `perpetuallyLockedBalance` when the lock is perpetual.

## Fix

**Let deposit_for accept a perpetual lock.** The require in `deposit_for` becomes
`_locked.end > block.timestamp || _locked.perpetuallyLocked`. A perpetual lock stores `end = 0`
but is live, so it now takes deposits like an unexpired lock. The PoC's ve already adds the
deposited value to `perpetuallyLockedBalance` for perpetual locks, the second half of the
recommendation, so that line is unchanged. Nothing else changes: the storage layout and the
interface are as before (`allowPerpetual`, the synthetic's switch for the control test, is kept
but no longer read).

```diff
     function deposit_for(uint256 tokenId, uint256 value) external {
         LockedBalance memory _locked = locked[tokenId];
-        // @> VULN: perpetual locks keep end at 0, so this require rejects the reward deposit.
-        require(_locked.end > block.timestamp || (allowPerpetual && _locked.perpetuallyLocked), "Cannot add to expired lock. Withdraw");
+        // FIX: a perpetual lock (end = 0) is live, so it accepts deposits like an unexpired lock.
+        require(_locked.end > block.timestamp || _locked.perpetuallyLocked, "Cannot add to expired lock. Withdraw");
         if (_locked.perpetuallyLocked) perpetuallyLockedBalance += value;
         locked[tokenId].amount = _locked.amount + value;
         require(token.transferFrom(msg.sender, address(this), value), "pull");
```

**Why it stops the exploit.** The harm is the reverting claim: `claim` routes the perpetual lock
into `deposit_for`, and the old require rejects `end = 0`, so the 100 RWD stays in the
distributor and the lock is credited 0. With the fix the require passes, the lock goes from 10 to
110 and `perpetuallyLockedBalance` grows by 100. The run's own check that the claim reverted
(`require(claimReverted)`) then fails with `claim reverts` and the run is rolled back. Replaying
the same fund and claim on the same contracts credits the lock with 100 and leaves 0 in the
distributor.

**Provenance.** Pashov Audit Group's recommendation for H-01: accept `perpetuallyLocked` in the
`deposit_for` require and add the value to `perpetuallyLockedBalance`. 0x52's review of the same
Hyperstable code ([report](https://github.com/IAm0x52/audit-portfolio/blob/main/reports/25-03-20-hyperstable.md))
reports this check as fixed as recommended in commit `fa26780` of `hyperstable/contracts`; that
repository is not public, so the shipped diff could not be read and the patch follows the
recommendation.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57822-h-01-faulty-deposit-for-check-pashov-audit-group-none-hypers.sol](patch/src/test/57822-h-01-faulty-deposit-for-check-pashov-audit-group-none-hypers.sol);
[test/57822-h-01-faulty-deposit-for-check-pashov-audit-group-none-hypers_patch.sol](test/57822-h-01-faulty-deposit-for-check-pashov-audit-group-none-hypers_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_perpetual_lock_is_credited_zero` (control, original code) | PASS: claim reverts, lock credited 0, 100 RWD still pending and held by the distributor |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `claim reverts`; the same claim then pays 100, lock amount 110, `perpetuallyLockedBalance` 100, distributor holds 0 |
| `test_patched_timedLocksUnchanged` (functionality) | PASS: a live timed lock is credited (10 → 15 → 35); an expired timed lock is still rejected and its 7 RWD reward is paid to the owner |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed ve. "Go to the fix" stops on the require that now lets the perpetual
lock through.

## Sources

- [AuditVault finding 57822](https://github.com/Auditware/AuditVault/blob/main/findings/57822-h-01-faulty-deposit-for-check-pashov-audit-group-none-hypers.md)
- [Pashov Hyperstable review, 19 March 2025](https://github.com/pashov/audits/blob/master/team/md/Hyperstable-security-review_2025-03-19.md)

### Taxonomy

- `severity/high`
- `vuln/logic/wrong-condition` · `vuln/logic/missing-check` · `vuln/dos/frozen-funds`
