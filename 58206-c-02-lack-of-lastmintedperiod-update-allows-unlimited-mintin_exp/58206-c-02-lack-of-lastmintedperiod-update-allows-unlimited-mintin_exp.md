# KittenSwap: missing lastMintedPeriod update allows unlimited minting

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: AuditVault finding 58206 -->

## Root cause

updatePeriod() mints the weekly emission when currentPeriod>lastMintedPeriod but never updates lastMintedPeriod, so the condition stays true forever and anyone can mint the emission repeatedly - unlimited Kitten supply (9 extra periods = 1800e18 over-minted).

```solidity
        uint256 currentPeriod = getPeriod();
        if (currentPeriod > lastMintedPeriod) { // @> VULN (this line)
```

## Why it's exploitable here

updatePeriod() mints the weekly emission when currentPeriod>lastMintedPeriod but never updates lastMintedPeriod, so the condition stays true forever and anyone can mint the emission repeatedly - unlimited Kitten supply (9 extra periods = 1800e18 over-minted).

## Attack path

```mermaid
flowchart TD
  S0["Vulnerable line"]
  S1["Step"]
  S2["Step"]
  S3["Step"]
  S4["Step"]
  H["updatePeriod() mints the weekly emission when currentPeriod>"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L58** — Vulnerable line: Executes `if (currentPeriod > lastMintedPeriod) {`
2. **L59** — Step: Executes `kitten.mint(rebaseReward, WEEKLY_EMISSION);`
3. **L66** — Step: Executes ``
4. **L67** — Step: Executes ``
5. **L69** — Step: Executes ``
6. **L72** — Step: Executes `address internal constant REBASE = address(0xBEEF);`

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58206-c-02-lack-of-lastmintedperiod-update-allows-unlimited-mintin_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Record lastMintedPeriod after minting the period's emission.** `updatePeriod()` now ends its
minting branch with `lastMintedPeriod = currentPeriod;`, the one line Pashov Audit Group
recommended. The `currentPeriod > lastMintedPeriod` gate is then true only once per period.
Nothing else changes: no new state, no new function, same storage layout and interface (the
other changed line only rewrites the `@> VULN` comment on the gate).

```diff
     function updatePeriod() external {
         uint256 currentPeriod = getPeriod();
-        if (currentPeriod > lastMintedPeriod) { // @> VULN: mints when currentPeriod > lastMintedPeriod but never sets lastMintedPeriod = currentPeriod, so this stays true forever and minting is unbounded
+        if (currentPeriod > lastMintedPeriod) { // gate: true only until this period has been minted (see the FIX line below)
             kitten.mint(rebaseReward, WEEKLY_EMISSION);
             kitten.mint(voter, WEEKLY_EMISSION);
-            // MISSING: lastMintedPeriod = currentPeriod;
+            lastMintedPeriod = currentPeriod; // FIX: record the minted period so each period mints once
         }
     }
```

**Why it stops the exploit.** The attack calls `updatePeriod()` 10 times in the same period
(period 1). On the patched Minter the first call mints the period's 200 KITTEN (100 to
`rebaseReward`, 100 to `voter`) and sets `lastMintedPeriod` to 1; the other nine calls see
`1 > 1` is false and mint nothing. The supply is 200 KITTEN instead of 2000, so the exploit's
harm check `require(totalMinted == CALLS * PER_PERIOD)` reverts with `minting not unbounded`, the
whole run is rolled back and the sink receives 0 KITTEN (1800 KITTEN over-minted on the original
code).

**Provenance.** The fix is the recommendation in the Pashov Audit Group KittenSwap review
([finding C-02](https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-06-12.md)):
add `lastMintedPeriod = currentPeriod;` at the end of the minting branch, after the `Mint` event.
The report lists a fixes-review commit (`Kittenswap/contracts` 83798b6), but that repository is not
public, so the shipped change could not be checked. The PoC's Minter has no `Mint` event, so the
line replaces the PoC's `// MISSING:` comment as the last statement of the branch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58206-c-02-lack-of-lastmintedperiod-update-allows-unlimited-mintin.sol](patch/src/test/58206-c-02-lack-of-lastmintedperiod-update-allows-unlimited-mintin.sol);
[test/58206-c-02-lack-of-lastmintedperiod-update-allows-unlimited-mintin_patch.sol](test/58206-c-02-lack-of-lastmintedperiod-update-allows-unlimited-mintin_patch.sol)
runs the same `Exploit` against it.

```bash
cd 58206-c-02-lack-of-lastmintedperiod-update-allows-unlimited-mintin_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_unlimitedMinting` (control, original code) | PASS: 10 calls mint 2000 KITTEN in one period, 1800 KITTEN over-minted |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `minting not unbounded`; supply 0, sink 0; 10 direct calls then mint 200 KITTEN only, `lastMintedPeriod` = 1 |
| `test_patched_mintsOncePerPeriod` (Minter still works) | PASS: period 1 mints 200 KITTEN once, period 2 mints another 200 once (400 total, 200 to each recipient) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Minter. "Go to the fix" stops on the new
`lastMintedPeriod = currentPeriod` line in the first `updatePeriod()` call.
