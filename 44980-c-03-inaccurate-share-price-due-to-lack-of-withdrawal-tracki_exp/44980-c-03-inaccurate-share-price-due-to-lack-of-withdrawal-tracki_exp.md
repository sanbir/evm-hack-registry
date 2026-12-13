# Nexus: withdrawals are invisible to the share price, so Carol is underpaid

> **Vulnerability classes:** `vuln/logic/price-calculation` · `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44980-c-03-inaccurate-share-price-due-to-lack-of-withdrawal-tracki.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Carol receives 1024390243902439024 instead of her 1 ETH plus the 0.05 ETH reward. 25609756097560976 wei stays in the vault |
| **Vulnerable contract** | `DepositETH._updateSharePrice` and `DepositETH.withdraw` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |

## TL;DR

`withdraw` pays the asset amount and does not add it to `ethWithdrawn` or burn the shares in `nETHMinted`. The next share price still divides by `ethDeposited - ethWithdrawn + rewardsClaimed`. After Alice exits, her shares and her ETH are still inside that fraction. Carol deposits 1 ETH, earns a second 0.05 ETH, and is quoted 1.024 ETH instead of 1.05 ETH. The difference remains in the contract. Updating the two counters pays Carol the remaining rewards and leaves only the 1 wei of rounding dust.

## The vulnerable code

```solidity
sharePrice = (nETHMinted) * BASE / (ethDeposited - ethWithdrawn + rewardsClaimed); // @> VULN: ethWithdrawn stays 0 and nETHMinted still counts exited shares
```

```solidity
amount = shares * BASE / sharePrice;
sharesOf[msg.sender] -= shares;
// FIX: ethWithdrawn += amount; nETHMinted -= shares;
token.transfer(msg.sender, amount);
```

The report's scenario uses a 0.05 ETH reward. Integer division makes Alice's payout 1050000000000000001, so the run mints 1 wei of dust so that transfer can succeed. The dust is not the bug. The control, which writes both counters, pays Carol `1.05 ETH - 1 wei` and leaves that single wei.

## Root cause

The price formula treats withdrawn assets and burned shares as still present because the withdraw path never updates them. The second depositor is priced against a balance the contract no longer has.

## Preconditions

- `sharePrice` starts at 1e18 and the first deposit mints 1 share per 1 asset.
- Rewards are posted with `earn`, which is the report's `rewardsClaimed` update. No time lock is required.

## Attack walkthrough

1. Alice deposits 1 ETH and receives 1e18 shares.
2. The vault earns 0.05 ETH. `sharePrice` becomes 952380952380952380.
3. Alice withdraws 1050000000000000001. `ethWithdrawn` stays 0.
4. Carol deposits 1 ETH and receives 952380952380952380 shares.
5. The vault earns another 0.05 ETH. The price uses Alice's ghost shares.
6. Carol withdraws 1024390243902439024. The vault keeps 25609756097560976.

## Diagrams

```mermaid
flowchart TD
    A["Alice deposits 1 ETH and the vault earns 0.05"] --> B["Alice withdraws about 1.05 ETH"]
    B --> C["VULN ethWithdrawn and nETHMinted are not updated"]
    C --> D["Carol deposits 1 ETH against the stale price"]
    D --> E["Second reward is priced with Alice still inside the formula"]
    E --> F["Carol receives 1.024 ETH and 25609756097560976 wei stays stuck"]
```

## Impact

Carol, the only remaining depositor, does not receive the reward that accrued while she held the live shares. The shortfall is stuck in `DepositETH`. The same missing updates apply to the report's `DepositUSD` path. The numbers above are the report's 0.05 ETH scenario under integer division.

## Remediation

Before the transfer, add `ethWithdrawn += amount` and `nETHMinted -= shares`, which is the control contract. Carol then receives the assets that are actually still in the vault.

## Fix

**Record each withdrawal in ethWithdrawn and burn its shares from nETHMinted.** `withdraw` gains
two writes before the transfer: `ethWithdrawn += amount` and `nETHMinted -= shares`. The price line
keeps the same formula but adds before it subtracts (`ethDeposited + rewardsClaimed - ethWithdrawn`):
once `ethWithdrawn` counts payouts, which include rewards, the old left-to-right order would
underflow and make every `earn()` revert. The storage layout and the interface are unchanged.

```diff
             sharePrice = BASE;
         } else {
-            sharePrice = (nETHMinted) * BASE / (ethDeposited - ethWithdrawn + rewardsClaimed); // @> VULN: ethWithdrawn stays 0 and nETHMinted still counts exited shares
+            sharePrice = (nETHMinted) * BASE / (ethDeposited + rewardsClaimed - ethWithdrawn); // FIX: add before subtracting, ethWithdrawn now includes paid-out rewards
         }
     }
 
         require(sharesOf[msg.sender] >= shares, "shares");
         amount = shares * BASE / sharePrice;
         sharesOf[msg.sender] -= shares;
-        // FIX: ethWithdrawn += amount; nETHMinted -= shares;
+        ethWithdrawn += amount; // FIX: the paid-out assets leave the price denominator
+        nETHMinted -= shares; // FIX: the exited shares are burned
         token.transfer(msg.sender, amount);
     }
```

**Why it stops the exploit.** The harm comes from Alice's exit staying inside the price fraction.
With the fix, her 1050000000000000001 wei payout is added to `ethWithdrawn` and her 1e18 shares are
burned, so `nETHMinted` is 0 when Carol deposits. The second 0.05 ETH reward prices Carol's 1e18
shares against 2e18 + 1e17 - 1050000000000000001 = 1049999999999999999 wei, the ETH actually left
in the vault (price 952380952380952381), and Carol withdraws 1049999999999999999: her 1 ETH plus
the whole reward, minus the 1 wei Alice's rounding took. The run's check that `ethWithdrawn` is
still 0 then reverts with `withdrawals untracked` and the run is rolled back. Replaying the same
steps on the patched vault leaves only that 1 wei in `DepositETH`, instead of the
25609756097560976 wei stuck before.

**Provenance.** Pashov Audit Group's recommendation for [C-03]: update `ethWithdrawn` and burn the
shares from `nETHMinted` before the transfer. In the Nexus code the withdrawal is two-step, so the
report stores the shares in the withdrawal request and applies both writes in `executeWithdrawal`;
this reduction pays out in one `withdraw` call, so both writes go there. Tracking `ethWithdrawn`
alone is not enough: as soon as total payouts exceed total deposits while shares are still
outstanding (normal once depositors exit with profit), `ethDeposited - ethWithdrawn + rewardsClaimed`
underflows. The same report files that separately as [H-05] and recommends reordering the terms to
`ethDeposited + rewardsClaimed - ethWithdrawn`; the patch applies that reorder on the price line,
which gives the same value whenever the old order did not underflow, so the numbers in this run are
unchanged. The report lists a fixes-review commit in `Nexus-2023/NativeYield`, but that repository
is not public, so the shipped code could not be checked. The control contract `DepositETHFixed` in
the PoC has the same two writes but keeps the old term order.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44980-c-03-inaccurate-share-price-due-to-lack-of-withdrawal-tracki.sol](patch/src/test/44980-c-03-inaccurate-share-price-due-to-lack-of-withdrawal-tracki.sol);
[test/44980-c-03-inaccurate-share-price-due-to-lack-of-withdrawal-tracki_patch.sol](test/44980-c-03-inaccurate-share-price-due-to-lack-of-withdrawal-tracki_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_carol_is_underpaid_and_rewards_stick` (control, original code) | PASS: Carol receives 1024390243902439024, `ethWithdrawn` stays 0, 25609756097560976 wei stuck |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `withdrawals untracked`; replaying the steps, Carol receives 1049999999999999999, `ethWithdrawn` is 2.1e18, `nETHMinted` is 0, 1 wei remains |
| `test_patched_partialWithdrawalKeepsRewardsProRata` (functionality) | PASS: two 1 ETH depositors, a half withdrawal between two 0.1 ETH rewards; Alice gets 525000000000000000 + 558333333333333333, Bob 1116666666666666667, 2.2e18 paid out, 0 left |
| `test_patched_earnAfterProfitableExit` (functionality) | PASS: deposit 1 ETH, earn 0.1 ETH, withdraw 95% of the shares for 1045000000000000001 (`ethWithdrawn` > `ethDeposited` with 0.05e18 shares left); `earn(0.01 ETH)` still succeeds (price 769230769230769242) and the last shares redeem 64999999999999999, 0 left |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on `ethWithdrawn += amount` in Alice's
withdrawal.

## How to reproduce

```bash
cd 44980-c-03-inaccurate-share-price-due-to-lack-of-withdrawal-tracki_exp
forge test -vv
```

`test_exploit_carol_is_underpaid_and_rewards_stick` asserts Carol's 1.024 ETH payout, a zero `ethWithdrawn`, and the stuck remainder. `test_control_tracking_withdrawals_pays_carol_the_full_reward` asserts the tracked path pays Carol `1.05 ETH - 1 wei`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44980-c-03-inaccurate-share-price-due-to-lack-of-withdrawal-tracki.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Nexus-security-review_2024-11-29.md
- The share-price formula and the seven-step scenario are quoted in the finding. The reduction keeps that formula.
