# Napier: claiming YBT early pays Alice 56.25 rewards and Bob 43.75 for the same YT

> **Vulnerability classes:** vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53034-wrong-reward-distribution-formula-yt-holders-can-get-more-re.md -->
<!-- date: 2025-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Bob receives 43.75 reward tokens instead of 50. Alice receives 56.25 for the same 50 YT |
| **Vulnerable contract** | `YieldRewards.updateIndex` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (Alice) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | External rewards accrue as `totalAccrued / ytSupply`, ignoring YBT already claimed out of the PT |

## TL;DR

`updateIndex` adds `divWad(totalAccrued, ytSupply)` and `accrueUserReward` pays that index delta times the user's YT balance. The formula does not notice that claimed YBT has left the PT and now earns rewards for the claimer alone. Alice and Bob each hold 50 of 100 YT. The first leg pays 25 each. Alice claims 25 YBT. The remaining 75 YBT earn 37.5, still split 18.75/18.75 by YT, and Alice's 25 YBT earns another 12.5 privately. Alice is paid 56.25. Bob is paid 43.75. If nobody claims early, each is paid 50.

## Background

Cantina's February 2025 Napier contest, reported by Catowice. YT holders are also entitled to external rewards that accrue to YBT. The index in `RewardMathLib.updateIndex` divides the new rewards by YT supply only. The report's scenario 2 is the one this run executes: exchange rate 1 to 2 pays 50 rewards on 100 YBT, Alice claims, then the move from rate 2 to 3 pays 37.5 on the 75 YBT left in the PT and 12.5 on Alice's claimed YBT.

## The vulnerable code

```solidity
if (ytSupply_ == 0) return (index_, totalAccrued);
// @> VULN: the index is totalAccrued / ytSupply, so YBT already claimed out of the PT still earns a private reward
newIndex = index_ + FixedPointMathLib.divWad(totalAccrued, ytSupply_);
lostReward = totalAccrued - FixedPointMathLib.mulWad(ytSupply_, newIndex - index_);
```

User accrual, from the same report:

```solidity
uint256 accrued = FixedPointMathLib.mulWad(ytBal, index_ - prev.userIndex);
users[account].accrued = prev.accrued + accrued;
```

## Root cause

The YT index assumes every reward-bearing YBT is still inside the PT and that the whole accrual is shared by YT balances. Claiming YBT moves principal out of the PT without reducing the claimer's YT share. The removed YBT then earns its own rewards, and the smaller PT accrual is still divided by the original YT supply.

## Preconditions

- Alice and Bob each hold 50 YT. Total supply is 100. The PT holds 100 YBT.
- The first distribution is 50 rewards. Alice then claims 25 YBT.
- The second PT distribution is 37.5 rewards. Alice's 25 YBT earns 12.5 on the side.

## Attack walkthrough

1. `distribute(50)` sets the index to 0.5. Each 50 YT balance accrues 25.
2. Alice claims 25 YBT. The PT has 75 YBT left.
3. `distribute(37.5)` adds 0.375 to the index. Alice and Bob each accrue 18.75.
4. The 25 claimed YBT is credited 12.5, added only to Alice.
5. Alice is paid 56.25. Bob is paid 43.75.
6. The control skips the claim and distributes 50 then 50. Each user is paid 50.

## Diagrams

```mermaid
flowchart TD
    A["Alice and Bob each hold 50 YT and the PT holds 100 YBT"] --> B["First 50 rewards split 25 and 25 by YT supply"]
    B --> C["Alice claims 25 YBT and the PT is left with 75"]
    C --> D["VULN index still divides the next 37.5 by the full YT supply"]
    D --> E["Alice also keeps 12.5 earned by the claimed YBT"]
    E --> F["Alice is paid 56.25 and Bob is paid 43.75"]
    B --> G["Control does not claim early"]
    G --> H["The next 50 rewards also split evenly and each user is paid 50"]
```

## Impact

Bob receives 43.75 reward tokens instead of the 50 he receives when nobody claims early. Alice receives 56.25, which is her 43.75 YT share plus the 12.5 that the claimed YBT earned outside the index. The 12.5 is taken from the rewards the full YBT balance would have shared.

## Remediation

When YBT is claimed out of the PT, stop paying that balance a private reward on top of a full YT share, or accrue the external rewards on the YBT that actually remains in the PT and socialize them. The control's no-early-claim path pays 50 to each holder.

## Fix

**Share YT rewards by remaining YBT worth, not raw YT supply.** `updateIndex` now divides each reward leg by `ptYbt`, the YBT still held by the PT, and `accrueUserReward` pays `ytBalance - ybtBalance` (YT minus YBT already claimed). `claimYbt` accrues at the pre-claim share before the YBT leaves. Storage layout of the original mappings is unchanged; the public functions keep the same signatures. This is the Cantina recommendation ([Napier v2 contest report](https://cdn.cantina.xyz/reports/cantina_competition_napier_february2025.pdf)): split rewards by the YBT amount the YT is worth, versus the YBT the PT still holds.

```diff
-    function updateIndex(uint256 index_, uint256 ytSupply_, uint256 totalAccrued)
+    function updateIndex(uint256 index_, uint256 ybtShares_, uint256 totalAccrued)
         internal
         pure
         returns (uint256 newIndex, uint256 lostReward)
     {
-        if (ytSupply_ == 0) return (index_, totalAccrued);
-        // @> VULN: the index is totalAccrued / ytSupply, so YBT already claimed out of the PT still earns a private reward
-        newIndex = index_ + FixedPointMathLib.divWad(totalAccrued, ytSupply_);
-        lostReward = totalAccrued - FixedPointMathLib.mulWad(ytSupply_, newIndex - index_);
+        if (ybtShares_ == 0) return (index_, totalAccrued);
+        // FIX: divide by the YBT still held by the PT, the YBT amount the outstanding YT is worth
+        newIndex = index_ + FixedPointMathLib.divWad(totalAccrued, ybtShares_);
+        lostReward = totalAccrued - FixedPointMathLib.mulWad(ybtShares_, newIndex - index_);
     }

-    function accrueUserReward(address account, uint256 index_, uint256 ytBal) internal {
+    function accrueUserReward(address account, uint256 index_, uint256 rewardShares) internal {
         UserReward memory prev = users[account];
-        uint256 accrued = FixedPointMathLib.mulWad(ytBal, index_ - prev.userIndex);
+        uint256 accrued = FixedPointMathLib.mulWad(rewardShares, index_ - prev.userIndex);
         users[account].accrued = prev.accrued + accrued;
         users[account].userIndex = index_;
     }

     function distribute(uint256 totalAccrued) external {
-        (uint256 newIndex,) = updateIndex(index, ytSupply, totalAccrued);
+        (uint256 newIndex,) = updateIndex(index, ptYbt, totalAccrued);
         index = newIndex;
         reward.mint(address(this), totalAccrued);
     }

     function accrue(address account) external {
-        accrueUserReward(account, index, ytBalance[account]);
+        accrueUserReward(account, index, _rewardShares(account));
     }

     function claimYbt(address account, uint256 amount) external {
         require(ptYbt >= amount, "ybt");
+        // Accrue at the pre-claim share: claiming YBT reduces the YBT this YT is worth.
+        accrueUserReward(account, index, _rewardShares(account));
+        require(_rewardShares(account) >= amount, "shares");
         ptYbt -= amount;
         ybtBalance[account] += amount;
         require(ybt.transfer(account, amount), "ybt out");
     }

+    /// YBT the account's YT is still worth: unclaimed yield plus principal, equal to
+    /// ytBalance minus YBT already claimed. Constant until this account claims.
+    function _rewardShares(address account) internal view returns (uint256) {
+        return ytBalance[account] - ybtBalance[account];
+    }
+
```

**Why it stops the exploit.** After the first 50 is still split 25 / 25, Alice claims 25 YBT and her reward share falls from 50 to 25 while the PT holds 75. The next 37.5 is divided by 75, so Alice accrues 12.5 and Bob accrues 25. Alice's claimed YBT still earns 12.5 privately, and both holders are owed 50. `run()` then hits `require(alicePaid == 56.25 ether, "alice")` and reverts, so neither payout sticks. The no-early-claim path still pays 50 to each holder.

**Provenance.** The finding's recommended mitigation is the source of this change. Napier acknowledged the issue and did not ship a code fix. The contest judge wrote that the expanded share `unclaimed + YT/scale` would need a global holder update; Pendle's YT accounting shows the same share is constant until that holder claims, so the patch uses the claimed-YBT balance this model already stores. The recommendation's second worked example labels both rows "Bob"; the 8.33 + 50/3 row is Alice.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/53034-wrong-reward-distribution-formula-yt-holders-can-get-more-re.sol](patch/src/test/53034-wrong-reward-distribution-formula-yt-holders-can-get-more-re.sol); [test/53034-wrong-reward-distribution-formula-yt-holders-can-get-more-re_patch.sol](test/53034-wrong-reward-distribution-formula-yt-holders-can-get-more-re_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_alice_receives_56_25_and_bob_43_75` (control, original code) | PASS: Alice 56.25, Bob 43.75 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `alice`; replay of the same steps pays 50 and 50 |
| `test_patched_noEarlyClaimAndFirstLegStillWork` (honest path) | PASS: no early claim pays 50 each; first leg still credits 25 each |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed book. "Go to the fix" stops on the second `updateIndex` division, which now uses the 75 YBT left in the PT.

## How to reproduce

```bash
cd 53034-wrong-reward-distribution-formula-yt-holders-can-get-more-re_exp
forge test -vv
```

`test_exploit_alice_receives_56_25_and_bob_43_75` asserts the two balances. `test_control_no_early_claim_pays_50_each` asserts 50 and 50. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/53034-wrong-reward-distribution-formula-yt-holders-can-get-more-re.md
- Report: https://cdn.cantina.xyz/reports/cantina_competition_napier_february2025.pdf
