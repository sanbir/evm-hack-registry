# The house-fee cap pays 11800000 wei of MONT instead of 5000 MONT

> **Vulnerability classes:** `vuln/arithmetic/decimal-mismatch` · `vuln/logic/fee-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/38014-c-01-the-house-fee-cap-mechanism-is-flawed-pashov-audit-grou.md -->
<!-- date: 2024-09 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Player receives 11800000 wei of MONT instead of 5000 ether |
| **Vulnerable contract** | `MontRewardManager.transferPlayerRewards` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (the winning player) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-09 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | MONT reward capped by a USDT amount |

## TL;DR

The report's `test_revealCardWithTheRightData` log is reproduced: USDT bet 1000000, USDT won 11800000, expected MONT reward 5000 ether, actual credit 11800000. Price 8 and house fee 50000 make `((houseFee * 1e18 * 8) / 10) / price` equal 5000 ether. The next line replaces that reward with `_totalAmount` because a wei of MONT is compared with a 6-decimal USDT amount. Without the comparison the same inputs mint 5000 ether.

## Background

Pashov Audit Group's Dumont review, added to the audits repo on 16 September 2024, finding C-01. The reviewed commit is `3165eff301b2fe23a6ca38d785075e507d9ae879` of `dumontgg/dumont-contract-v1`. MONT has 18 decimals and the won amount is USDT.

## The vulnerable code

```solidity
uncapped = reward;
if (reward > totalAmount) {
    reward = totalAmount; // @> VULN: 18-decimal MONT is replaced by the 6-decimal USDT total
    // FIX: delete the cap, or scale totalAmount by 1e12 before comparing
}
```

The change that removes the harm:

```diff
- if (reward > totalAmount) {
-     reward = totalAmount;
- }
```

## Root cause

`reward` is an 18-decimal token amount. `_totalAmount` is the USDT the player won, at 6 decimals. The comparison is true for any ordinary MONT reward, so the player is credited the USDT figure as if it were MONT wei.

## Preconditions

- `getMontPrice` returns 8.
- House fee is 50000, bet is 1000000, and `_totalAmount` is 11800000, the values that reproduce the report's log.
- The player is the caller of `run`.

## Attack walkthrough

1. The formula computes 5000 ether and stores it as `uncapped`.
2. The cap assigns 11800000.
3. The player is minted 11800000 wei of MONT.
4. `transferUncapped` with the same fee and price mints 5000 ether.

## Diagrams

```mermaid
flowchart TD
    A["Formula computes 5000 ether of MONT"] --> B["VULN reward is compared with 11800000 USDT units"]
    B --> C["Player is minted 11800000 wei of MONT"]
    A --> D["Control without the cap mints 5000 ether"]
```

## Impact

The winning player is underpaid by `5000 ether - 11800000` wei of MONT. The report's own log shows the same two numbers.

## Remediation

Remove the cap, which is the report's first recommendation. If a cap is kept, scale the USDT amount to 18 decimals before comparing it with `reward`.

## Fix

**Remove the cap that compares the MONT reward with the USDT total.** `transferPlayerRewards`
no longer replaces `reward` with `totalAmount`; the computed MONT reward is credited and minted
as is. Nothing else changes: the storage layout and the interface are the same, and the
`totalAmount` parameter is kept (now unused).

```diff
         uint256 houseFeeFixedPoint = houseFee * 1e18;
         reward = ((houseFeeFixedPoint * 8) / 10) / price;
         uncapped = reward;
-        if (reward > totalAmount) {
-            reward = totalAmount; // @> VULN: 18-decimal MONT is replaced by the 6-decimal USDT total
-            // FIX: delete the cap, or scale totalAmount by 1e12 before comparing
-        }
+        // FIX: the cap is removed. reward is an 18-decimal MONT amount and totalAmount
+        // is a 6-decimal USDT amount, so `reward > totalAmount` compared different units
+        // and replaced the MONT reward with the USDT figure. The computed reward is
+        // credited in full, as the report's first recommendation says.
         balances[player] += reward;
         mont.mint(player, reward);
         paid = reward;
```

**Why it stops the exploit.** The harm is the comparison: 5000 ether of MONT is larger than the
11800000 USDT units, so the player was credited 11800000 wei. With the comparison gone the same
reveal (bet 1000000, won 11800000, house fee 50000) credits and mints 5000 ether, the amount
`transferUncapped` pays. The run's check that the player was paid the capped figure
(`require(paid == 11_800_000, "capped")`) reverts with `capped` and the run is rolled back.
Made directly, the same reveal leaves the player with 5000 ether of MONT.

**Provenance.** Pashov's first recommendation for C-01: remove the cap
([report](https://github.com/pashov/audits/blob/master/team/md/Dumont-security-review.md)).
Dumont shipped the second recommendation instead, in commit
[c0b65f1](https://github.com/matinkaboli/dumont-contract-v1/commit/c0b65f115436bca5ab9435ec2b17fe51da85509e)
(part of the fixes-review commit `8bb7d87`; the original `dumontgg` repository is no longer public,
this is a public copy): it keeps the cap but compares `reward` with `_totalAmount * 1e12`, and
reworks the price quote. That corrects the decimals but still compares a MONT amount with a USDT
value. With this PoC's price of 8 it would cap the 5000e18 reward at 11.8e18, so the player
would still be underpaid; the patch therefore removes the comparison.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/38014-c-01-the-house-fee-cap-mechanism-is-flawed-pashov-audit-grou.sol](patch/src/test/38014-c-01-the-house-fee-cap-mechanism-is-flawed-pashov-audit-grou.sol);
[test/38014-c-01-the-house-fee-cap-mechanism-is-flawed-pashov-audit-grou_patch.sol](test/38014-c-01-the-house-fee-cap-mechanism-is-flawed-pashov-audit-grou_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_caps_mont_at_usdt_amount` (control, original code) | PASS: formula 5000 ether, player paid 11800000 wei |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `capped`, nothing minted; the same reveal then pays the player 5000 ether of MONT |
| `test_patched_rewardsFollowHouseFee` (functionality) | PASS: win 5000 ether (equal to `transferUncapped`), loss 10000 ether, small win 0.8 ether; balances and supply add up |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed reward manager. "Go to the fix" stops where the full 5000 ether is
credited to the player.

## How to reproduce

```bash
cd 38014-c-01-the-house-fee-cap-mechanism-is-flawed-pashov-audit-grou_exp
forge test -vv
```

`test_exploit` is the harm. The control test is the guarded path. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/38014-c-01-the-house-fee-cap-mechanism-is-flawed-pashov-audit-grou.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Dumont-security-review.md
- Reviewed tree: https://github.com/dumontgg/dumont-contract-v1/tree/3165eff301b2fe23a6ca38d785075e507d9ae879
