# KittenSwap — Lack of `lastMintedPeriod` update allows unlimited minting of Kitten

> **Vulnerability classes:** access-roles · specific-token-type · inflation

> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork.
> [output.txt](output.txt) · [test/58066-…sol](test/58066-c-02-lack-of-lastmintedperiod-update-allows-unlimited-mintin.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58066-c-02-lack-of-lastmintedperiod-update-allows-unlimited-mintin.md -->
<!-- date: 2025-06 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/farm` · `sector/token` · `severity/high` · genome: `access-roles` · `specific-token-type`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Kitten emissions mint unbounded once the first period elapses |
| **Protocol** | KittenSwap — `Minter.updatePeriod` |
| **Vulnerable code** | `if (currentPeriod > lastMintedPeriod)` never followed by `lastMintedPeriod = currentPeriod` |
| **Bug class** | Missing state update / emission guard bypass |
| **Finding** | Pashov Audit Group — KittenSwap 2025-06-12 · #58066 |
| **Report** | [KittenSwap-security-review_2025-06-12.md](https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-06-12.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/58066-c-02-lack-of-lastmintedperiod-update-allows-unlimited-mintin.md) |
| **Fix** | `lastMintedPeriod = currentPeriod` after the mint |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `Minter.updatePeriod()` is meant to mint weekly Kitten once per epoch period.
2. The guard is `if (currentPeriod > lastMintedPeriod)`.
3. After minting, the code never writes `lastMintedPeriod = currentPeriod`.
4. Once period advances past the initial value, every call remints the full weekly amount.

## Vulnerable code

```solidity
if (currentPeriod > lastMintedPeriod) { // @> VULN
    // mint emissions to rebaseReward + voter
    // FIX: lastMintedPeriod = currentPeriod;
    return true;
}
```

## Root cause

A one-sided guard: the comparison is present, but the state variable that makes it one-shot is never updated. After the first successful period, `lastMintedPeriod` stays at 0 forever.

## Preconditions

- At least one period has elapsed so `currentPeriod > lastMintedPeriod` (initially 1 > 0).
- Caller can invoke `updatePeriod` (permissionless in the audited design).

## Attack walkthrough

1. First `updatePeriod()` mints 1× weekly (legitimate).
2. Nine more calls each remint another weekly amount.
3. Supply = 10× weekly; `lastMintedPeriod` still 0.

## Diagrams

```mermaid
sequenceDiagram
  participant Anyone
  participant Minter
  participant Kitten
  Note over Minter: lastMintedPeriod = 0, currentPeriod = 1
  Anyone->>Minter: updatePeriod()
  Minter->>Kitten: mint weekly
  Note over Minter: lastMintedPeriod still 0
  Anyone->>Minter: updatePeriod() x9
  Minter->>Kitten: mint weekly x9
  Note over Kitten: supply = 10x weekly
```

## Impact

Unbounded Kitten inflation dilutes all holders and corrupts emissions to RebaseReward / Voter.

## Fix

**Record lastMintedPeriod after minting a period's emissions.** `updatePeriod()` writes
`lastMintedPeriod = currentPeriod` after the `Mint` event, before `return true`. The
comment on the guard that described the bug is reworded; nothing else changes: the
storage layout, the interface and the emission split are as before.

```diff
     function updatePeriod() external returns (bool) {
-        if (currentPeriod > lastMintedPeriod) { // @> VULN: lastMintedPeriod never assigned → guard always true after period 1
+        if (currentPeriod > lastMintedPeriod) { // one mint per period: lastMintedPeriod is recorded below
             uint256 emissions = weekly;
             // Split emissions (simplified): half rebase, half voter gauges.
             kitten.mint(rebaseReward, emissions / 2);
             kitten.mint(voter, emissions - emissions / 2);
 
             emit Mint(msg.sender, emissions, kitten.totalSupply(), 0);
 
-            // FIX: lastMintedPeriod = currentPeriod;
-            // (missing — this is the entire bug)
+            // FIX: record the minted period so the guard is false until the next period
+            lastMintedPeriod = currentPeriod;
 
             return true;
         }
```

**Why it stops the exploit.** The attack is a second `updatePeriod()` in the same period. With the
fix, the first call mints 1,000 KITTEN (500 to RebaseReward, 500 to the Voter) and stores
`lastMintedPeriod = 1`; the next call sees `1 > 1` is false and returns `false` without minting.
The exploit's `require(minter.updatePeriod(), "extra mint")` reverts and the whole run rolls back:
supply 0, nothing over-minted. Calling `updatePeriod()` ten times directly on the patched Minter
leaves supply at exactly one week (1,000 KITTEN) instead of the 10,000 the vulnerable Minter mints.

**Provenance.** Pashov Audit Group's recommendation for C-02: add
`lastMintedPeriod = currentPeriod` after the `Mint` event in `Minter.updatePeriod()`. The report
lists a fixes-review commit (Kittenswap/contracts `83798b6`), but the repository is private, and
the Minter implementations deployed on HyperEVM are not verified, so the shipped code could not be
checked. The patch adds the recommended line at the same place in the reduced Minter.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58066-c-02-lack-of-lastmintedperiod-update-allows-unlimited-mintin.sol](patch/src/test/58066-c-02-lack-of-lastmintedperiod-update-allows-unlimited-mintin.sol);
[test/58066-c-02-lack-of-lastmintedperiod-update-allows-unlimited-mintin_patch.sol](test/58066-c-02-lack-of-lastmintedperiod-update-allows-unlimited-mintin_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_unlimitedMinting` (control, original code) | PASS: 10 calls mint 10,000 KITTEN (10× weekly), 9 weeks extra, `lastMintedPeriod` still 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `extra mint`; supply 0 after the revert; 10 direct calls mint 1,000 KITTEN once, `lastMintedPeriod` = 1 |
| `test_patched_mintsOncePerPeriod` (functionality) | PASS: one mint per period (500/500 split), repeats are no-ops, the next period mints again (2,000 KITTEN after two periods) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Minter. "Go to the fix" stops on the new `lastMintedPeriod = currentPeriod` write.

## Sources

- [AuditVault #58066](https://github.com/Auditware/AuditVault/blob/main/findings/58066-c-02-lack-of-lastmintedperiod-update-allows-unlimited-mintin.md)
- [Pashov KittenSwap 2025-06-12](https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-06-12.md)
- Reduced from Kittenswap/contracts review commit `65c8bdd` (private at time of reduction; logic from report + Solidly-style minter)
