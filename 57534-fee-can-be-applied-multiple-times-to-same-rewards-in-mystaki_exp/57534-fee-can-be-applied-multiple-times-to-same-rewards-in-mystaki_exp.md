# Magic Yearn MyStaking: claim fees an already-net unclaimed balance

> **Vulnerability classes:** vuln/logic/reward-calculation
>
> **Reproduction:** faithful local reproduction of AuditVault 57534. `claimableAmount` applies the fee to `unclaimedAmount` that was already stored net of fee.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57534-fee-can-be-applied-multiple-times-to-same-rewards-in-mystaki.md -->
<!-- date: 2022-08 -->

## Root cause

`unclaimedAmount` is the post-fee balance. `claimableAmount` adds it into `gross` and takes `FEE_BPS` of that sum, so the same rewards are commissioned again.

```solidity
uint256 gross = unclaimedAmount[user] + pending[user];
fee = gross * FEE_BPS / 10_000;
// @> VULN: fee is taken from unclaimedAmount that was already stored net of fee
lastFee = fee;
```

A stored net balance of 1,000 RWD is charged 10 percent again. The user receives 900 RWD and the fee sink receives 100 RWD.

## Attack path

```mermaid
flowchart TD
    A["Store 1000 RWD already net of fee"] --> B["claim builds gross from that net balance"]
    B --> C["10 percent fee is applied again"]
    C --> D["Fee sink receives 100 RWD"]
    D --> E["User receives 900 RWD"]
```

## Impact

The user loses 100 RWD that had already been stored after a fee. The fixed claim pays the stored net balance with no second fee, so the user receives the full 1,000 RWD and the sink receives nothing.

## Fix

**Charge the claim fee on pending rewards only, not on the already-net unclaimed balance.**
`claimableAmount` now takes `FEE_BPS` of `pending[user]` instead of the `gross` sum, so the
`unclaimedAmount` that was stored after its fee is added to the payout in full. That is the only
code change: the storage layout, the interface and `claim()` are as before (the marker comment in
`claim()` is reworded).

```diff
     function claimableAmount(address user) public view returns (uint256 payout, uint256 fee) {
         uint256 gross = unclaimedAmount[user] + pending[user];
-        fee = gross * FEE_BPS / 10_000;
+        fee = pending[user] * FEE_BPS / 10_000; // FIX: only new rewards pay the fee; unclaimedAmount is already net
         payout = gross - fee;
     }
 
     function claim() external {
         (uint256 payout, uint256 fee) = claimableAmount(msg.sender);
-        // @> VULN: fee is taken from unclaimedAmount that was already stored net of fee
+        // fee covers only pending; the already-net unclaimedAmount is paid out in full
         lastFee = fee;
```

**Why it stops the exploit.** The run stores 1,000 RWD net of fee in `unclaimedAmount` and
claims it. With the fix the fee base is `pending`, which is 0, so the fee is 0 and the payout is
the full 1,000 RWD. The run's check that a 100 RWD second fee was taken
(`require(feeTaken == 100 ether, "second fee")`) reverts with `second fee`, the whole run is
rolled back and the fee sink holds 0 RWD. Claiming the same 1,000 RWD net balance on the patched
contract pays 1,000 RWD with a 0 fee. Rewards that have not paid the fee yet still do, once:
1,000 RWD net unclaimed plus 500 RWD pending pays a 50 RWD fee and 1,450 RWD to the user.

**Provenance.** Zokyo's recommendation ("Apply the fee only to rewards that don't include
unclaimed amount") in the
[Magic Yearn report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-08-17-Magic%20Yearn.md).
The re-audit marks the issue Verified with a client comment that unclaimed amounts are stored
without fees so the fee is applied once at claim; the report links no fix commit and no public
Magic Yearn `MyStaking` source was found, so the shipped change could not be checked. The patch
implements the recommendation on the vulnerable line. The PoC's `MyStakingFixed` control drops
`pending` altogether; the patch keeps it and still charges the fee on it.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57534-fee-can-be-applied-multiple-times-to-same-rewards-in-mystaki.sol](patch/src/test/57534-fee-can-be-applied-multiple-times-to-same-rewards-in-mystaki.sol);
[test/57534-fee-can-be-applied-multiple-times-to-same-rewards-in-mystaki_patch.sol](test/57534-fee-can-be-applied-multiple-times-to-same-rewards-in-mystaki_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_fee_applied_again_to_net_unclaimed` (control, original code) | PASS: fee 100 RWD to the sink, user gets 900 RWD of the 1,000 stored net |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `second fee`; sink holds 0 RWD; the same 1,000 RWD net claim then pays 1,000 RWD with a 0 fee |
| `test_patched_feeChargedOnceOnNewRewards` (functionality) | PASS: 1,000 net + 500 pending pays a 50 RWD fee and 1,450 RWD; 200 pending alone pays 20 RWD fee and 180 RWD |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed contract. "Go to the fix" stops on the fee line that now charges only
`pending`.

## PoC

```bash
cd 57534-fee-can-be-applied-multiple-times-to-same-rewards-in-mystaki_exp
forge test -vv
```

## Sources

- AuditVault finding 57534
- Zokyo, Magic Yearn, 2022-08-17: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-08-17-Magic%20Yearn.md
