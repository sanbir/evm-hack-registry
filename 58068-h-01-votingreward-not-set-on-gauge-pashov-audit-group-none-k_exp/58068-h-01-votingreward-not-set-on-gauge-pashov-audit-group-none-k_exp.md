# KittenSwap: the gauge never sets votingReward, so fees are not paid

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/missing-check · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58068-h-01-votingreward-not-set-on-gauge-pashov-audit-group-none-k.md -->
<!-- date: 2025-06 -->

## Key info

| | |
|---|---|
| **Protocol** | KittenSwap Gauge |
| **Finding** | Pashov H-01, AuditVault 58068 |
| **Vulnerable code** | `Gauge.forwardFees` / `notifyRewardAmount` |
| **Harm** | A depositor claim pays 0. 1000 of pair fees sit in the gauge. The control sets votingReward and pays the 1000 |
| **Chain** | local synthetic |

## TL;DR

`Gauge` never assigns `votingReward` and has no setter. After pair fees are pulled in, `forwardFees` approves that address and calls `notifyRewardAmount`. The address is zero, so the call reverts and `notified` stays 0. `claim` therefore pays 0. The 1000 that was pulled remains in the gauge. A gauge constructed with a voting-reward contract transfers that 1000 to the depositor and ends empty.

## The vulnerable code

```solidity
token.approve(address(votingReward), claimed0);
// @> VULN: votingReward is unset, so the fee notification reverts and nothing is paid
votingReward.notifyRewardAmount(address(token), claimed0);
```

The fix sets `votingReward` in the constructor, before any fee notification.

## Root cause

The storage slot for `votingReward` is left at zero. The notify path does not check it. A call to the zero address cannot record a reward, so the amount that `claim` reads stays zero. Fees that have already been pulled into the gauge are not forwarded.

## Preconditions

`votingReward` is the zero address. `pullFees` mints 1000 into the gauge, which is the result of `pair.claimFees`. `forwardFees` is a separate call so the pull is not rolled back when the notification reverts. The depositor then calls `claim`. `run()` does not warp.

## Attack walkthrough

1. `pullFees(1000)` mints 1000 into the gauge and stores `held`.
2. `forwardFees` approves the zero address and calls `notifyRewardAmount`.
3. The call reverts. `notified` is not set. The outer `run` catches the revert.
4. `claim` returns 0 and transfers nothing.
5. The gauge balance is still 1000.

The control constructs the gauge with a `Reward` contract. `forwardFees` succeeds, `transferFrom` pays the depositor 1000, and the gauge balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["Pair fees of 1000 are pulled into the gauge"] --> B["votingReward is still the zero address"]
    B --> C["VULN: notifyRewardAmount calls that address"]
    C --> D["The call reverts and notified stays 0"]
    D --> E["Depositor claim pays 0"]
    E --> F["1000 remains in the gauge"]
    F --> G["Control sets votingReward and pays the 1000 out"]
```

## Impact

Depositors are paid 0. The 1000 of fees sits in the gauge and is not distributed. Until a gauge with `votingReward` set replaces this one, every notification of these fees fails the same way. The control pays the 1000 to the depositor.

## Fix

**Set the gauge's votingReward when it is initialized.** This is Pashov's recommendation for
H-01: the `Gauge` constructor now assigns `votingReward`, so the fee notification calls a real
voting reward instead of the zero address. Once that call succeeds, the voting reward has pulled
the fees, so `forwardFees` clears `held` rather than also booking them in `notified` as
claimable from the gauge. The storage layout, the external interface and the `Exploit` are
unchanged.

```diff
     constructor(address token_) {
         token = MockToken(token_);
+        votingReward = IVotingReward(address(new Reward(msg.sender))); // FIX: set on initialization
     }
@@
-    // Quoted Gauge.notifyRewardAmount. votingReward was never assigned.
     function forwardFees() external {
         uint256 claimed0 = held;
         if (claimed0 > 0) {
             token.approve(address(votingReward), claimed0);
-            // @> VULN: votingReward is unset, so the fee notification reverts and nothing is paid
+            // FIX: votingReward was set in the constructor, so the fee notification reaches it
             votingReward.notifyRewardAmount(address(token), claimed0);
-            notified = claimed0;
+            held = 0; // the voting reward pulled the fees and paid them out
         }
     }
```

**Why it stops the exploit.** The harm needed `notifyRewardAmount` to hit the zero address and
revert, leaving the 1000 of pair fees in the gauge. With `votingReward` set, the notification
succeeds: the `Reward` pulls the 1000 and transfers it to the depositor, and the gauge's fee
balance ends at 0. `run()` then fails its own `require(votingReward == address(0))` with
`reward was set`, so the patched run reverts. Replaying the same calls step by step in the
patch test shows the depositor holding 1000, the gauge holding 0, and `claim` paying nothing
a second time.

**Provenance.** Pashov Audit Group's
[KittenSwap report](https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-06-12.md)
recommends setting `votingReward` on `Gauge` initialization. The report names a fixes-review
commit in `Kittenswap/contracts`, but that repository is private and the report has no
per-finding fix log, so the shipped change could not be checked. In KittenSwap the voter and
factory hand the gauge its existing `VotingReward` at initialization. In this reduction the
`Exploit` deploys the gauge with only the token and is also the depositor, so the patched
constructor creates the gauge's `Reward` (paying its deployer) itself; this keeps the `Exploit`
and the gauge's address unchanged. The `held = 0` line follows the PoC's own `GaugeFixed`: the
fees have left the gauge, so the gauge must not try to pay them again from an empty balance.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58068-h-01-votingreward-not-set-on-gauge-pashov-audit-group-none-k.sol](patch/src/test/58068-h-01-votingreward-not-set-on-gauge-pashov-audit-group-none-k.sol);
[test/58068-h-01-votingreward-not-set-on-gauge-pashov-audit-group-none-k_patch.sol](test/58068-h-01-votingreward-not-set-on-gauge-pashov-audit-group-none-k_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_claimPaysZeroWhileFeesSitInTheGauge` (control, original code) | PASS: notification reverts, claim pays 0, 1000 stays in the gauge |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `reward was set`; replayed step by step, the depositor receives 1000 and the gauge ends at 0 |
| `test_patched_feesForwardedEveryRound` (functionality) | PASS: two rounds of 300 and 700 reach the depositor, an empty round is a no-op, the gauge ends at 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed gauge. "Go to the fix" stops on the `notifyRewardAmount` call that
now reaches the voting reward and pays the 1000 out.

## How to reproduce

```bash
cd 58068-h-01-votingreward-not-set-on-gauge-pashov-audit-group-none-k_exp
forge test -vv
```

`run()` does not warp. The control test pays 1000 and leaves the gauge empty.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/58068-h-01-votingreward-not-set-on-gauge-pashov-audit-group-none-k.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-06-12.md
