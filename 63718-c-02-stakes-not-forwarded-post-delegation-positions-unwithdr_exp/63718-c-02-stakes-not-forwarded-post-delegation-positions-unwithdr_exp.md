# BOB: A user who re-stakes after delegating governance can never withdraw: unbond()/instantWithd

> **Vulnerability classes:** vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63718-c-02-stakes-not-forwarded-post-delegation-positions-unwithdr.md -->

## Root cause

A user who re-stakes after delegating governance can never withdraw: unbond()/instantWithdraw() revert because the surrogate holds only the 100-token pre-delegation portion while the exit paths pull the full 150, permanently freezing 150 staked tokens (50 stranded in BobStaking + 100 in the surrogate).

```solidity
    function stake(uint256 _amount, address receiver, uint256 lockPeriod) external {
        lockPeriod; // unused in this minimal repro
        IERC20(_stakingToken).safeTransferFrom(_stakeMsgSender(), address(this), _amount);
        stakers[receiver].amountStaked += _amount; // @> new stake credited but NOT forwarded to the surrogate when governanceDelegatee != 0 -> custody diverges from accounting
    }

```

## Why it's exploitable here

A user who re-stakes after delegating governance can never withdraw: unbond()/instantWithdraw() revert because the surrogate holds only the 100-token pre-delegation portion while the exit paths pull the full 150, permanently freezing 150 staked tokens (50 stranded in BobStaking + 100 in the surrogate).

## Attack path

```mermaid
flowchart TD
  S0["Token transfer helper"]
  S1["Stake entry point"]
  S2["Credit stake, but never forward it"]
  S3["Cache the staker address"]
  S4["First-time delegation check"]
  H["A user who re-stakes after delegating governance can never withdraw: u"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L43** — Token transfer helper: Setup: a checked `transferFrom` wrapper used to move staked tokens between the user, the contract and the surrogate.
2. **L142** — Stake entry point: `stake` takes an amount and receiver; once the user has delegated, new stakes must be forwarded into their delegation surrogate.
3. **L145** — Credit stake, but never forward it: Root cause: stake bumps `amountStaked` to 150 but never forwards the new tokens to the surrogate, which still holds only the pre-delegation 100.
4. **L151** — Cache the staker address: Setup: caches the caller as the staker for the delegation branch that follows.
5. **L154** — First-time delegation check: Branches on whether a surrogate exists; only the first delegation creates one, so later stakes take the skip path and never get routed in.
6. **L155** — Deploy the delegation surrogate: On first delegation, deploys a `DelegationSurrogate` for `_delegatee` — the 100-token portion is all that ever lands there.
7. **L177** — Exit pulls full stake from surrogate: Withdrawal reads the user's surrogate and tries to pull all 150, but it holds only 100, so `unbond`/`instantWithdraw` revert and funds freeze.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63718-c-02-stakes-not-forwarded-post-delegation-positions-unwithdr_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A user who re-stakes after delegating governance can never withdraw: unbond()/instantWithdraw() revert because the surrogate holds only the **. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Forward a new stake to the receiver's surrogate once they have delegated.** `stake()` now
checks `stakers[receiver].governanceDelegatee` and, when it is set, transfers the new `_amount`
on to that delegatee's `DelegationSurrogate`, so a delegated position is held in one place. The
exit paths, the storage layout and the interface are unchanged.

```diff
-    /// @notice Stake tokens for `receiver`. VULNERABILITY: when the receiver has
-    ///         already delegated (governanceDelegatee != 0) the new tokens are
-    ///         kept in THIS contract and never forwarded to the surrogate.
+    /// @notice Stake tokens for `receiver`. FIX: when the receiver has already
+    ///         delegated (governanceDelegatee != 0) the new tokens are forwarded
+    ///         to their surrogate, so the surrogate holds the full amountStaked.
     function stake(uint256 _amount, address receiver, uint256 lockPeriod) external {
         lockPeriod; // unused in this minimal repro
         IERC20(_stakingToken).safeTransferFrom(_stakeMsgSender(), address(this), _amount);
-        stakers[receiver].amountStaked += _amount; // @> new stake credited but NOT forwarded to the surrogate when governanceDelegatee != 0 -> custody diverges from accounting
+        stakers[receiver].amountStaked += _amount;
+        // FIX: enforce a single custody location while delegated
+        if (stakers[receiver].governanceDelegatee != address(0)) {
+            DelegationSurrogate s = storedSurrogates[stakers[receiver].governanceDelegatee];
+            IERC20(_stakingToken).safeTransfer(address(s), _amount);
+        }
     }
```

**Why it stops the exploit.** The freeze needs custody and accounting to drift apart: after
delegation the surrogate holds 100, the re-stake of 50 stays in `BobStaking`, and `unbond()` /
`instantWithdraw()` then try to pull the full 150 from the surrogate and revert. With the fix the
re-stake of 50 goes straight on to the surrogate, which then holds 150, equal to `amountStaked`.
`unbond()` pulls all 150 back, so the run's own `require(unbondReverted)` fails and `run()`
reverts with `unbond must revert (position frozen)`: nothing is frozen and no LOCKED-STAKE is
recorded. Stakes for a receiver who has not delegated still stay in `BobStaking`, as before.

**Provenance.** Pashov Audit Group's recommendation for C-02 (marked Resolved in the
[BOB Staking report](https://github.com/pashov/audits/blob/master/team/md/BOB-Staking-security-review_2025-10-18.md)):
its preferred option, forwarding `_amount` to the receiver's surrogate in `stake()` when
`governanceDelegatee != 0`, is adopted as written (`stakingToken` is `_stakingToken` here). The
report's fixes-review commit (`44842c6` in `bob-collective/bob-staking`) is in a repository that
is not publicly accessible, so the code BOB actually shipped could not be compared. The PoC file's
own `BobStakingFixed` negative control is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63718-c-02-stakes-not-forwarded-post-delegation-positions-unwithdr.sol](patch/src/test/63718-c-02-stakes-not-forwarded-post-delegation-positions-unwithdr.sol);
[test/63718-c-02-stakes-not-forwarded-post-delegation-positions-unwithdr_patch.sol](test/63718-c-02-stakes-not-forwarded-post-delegation-positions-unwithdr_patch.sol)
runs the same `Exploit` against it.

```bash
cd 63718-c-02-stakes-not-forwarded-post-delegation-positions-unwithdr_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reStakeAfterDelegation_positionFrozen` (control, original code) | PASS: surrogate 100, `BobStaking` 50, `amountStaked` 150; `unbond()` and `instantWithdraw()` revert; 150 frozen |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `unbond must revert (position frozen)`; replayed by hand, the surrogate holds 150 and `instantWithdraw()` returns all 150 to the staker |
| `test_patched_unbondAfterReStakePullsFullPosition` (functionality) | PASS: `unbond()` after a re-stake pulls the full 150 back into `BobStaking` |
| `test_patched_stakeCustodyFollowsReceiverDelegation` (functionality) | PASS: an undelegated stake stays in `BobStaking`; a stake made for a delegated receiver goes to their surrogate; she withdraws 150 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the transfer that moves the
re-staked 50 into the surrogate.
