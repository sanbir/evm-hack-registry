# Peapods — self-lending rewards are swapped to the borrow token and never become fTokens

> **Vulnerability classes:** `vuln/logic/reward-calculation` · `vuln/dos/frozen-funds`

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/45984-c-02-for-self-lending-pairs-rewards-will-be-stuck-pashov-aud_exp.sol](test/45984-c-02-for-self-lending-pairs-rewards-will-be-stuck-pashov-aud_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45984-c-02-for-self-lending-pairs-rewards-will-be-stuck-pashov-aud.md -->
<!-- date: 2024-11 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — **1,000** reward tokens become borrow-token underlying and stay stuck; stakers receive **0** pod LP |
| **Protocol** | Peapods `AutoCompoundingPodLp._tokenToPairedLpToken` |
| **Vulnerable code** | the `token != lpRewardsToken` branch returns the swap output and does not deposit into the lending pair |
| **Bug class** | Self-lending compounder never converts underlying into the paired fToken |
| **Finding** | Pashov C-02 — Peapods, 16 Nov 2024 · id 45984 |
| **Report** | [Peapods security review](https://github.com/pashov/audits/blob/master/team/md/Peapods-security-review_2024-11-16.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/45984-c-02-for-self-lending-pairs-rewards-will-be-stuck-pashov-aud.md) |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

For a self-lending pod the paired LP token is an fToken. `IS_PAIRED_LENDING_PAIR` therefore swaps rewards into the lending pair's borrow token, with the intention of depositing that token for fTokens.

That deposit happens only when the reward token equals `lpRewardsToken`. When it does not, `_tokenToPairedLpToken` returns the underlying amount. The later swap wants fTokens, reverts, and is swallowed by try/catch. The underlying sits in the compounder. `compounded` stays 0.

The fixed path deposits the underlying into the pair and mints 1,000 pod LP to the staker.

## The vulnerable code

```solidity
if (address(token) != address(lpRewardsToken)) {
    amountOut = _swap(token, swapOutput, amountIn);
    return amountOut; // @> VULN: underlying is returned, never deposited for fTokens
}
```

```diff
 if (address(token) != address(lpRewardsToken)) {
     amountOut = _swap(token, swapOutput, amountIn);
-    return amountOut;
+    swapOutput.approve(address(pairedLp), amountOut);
+    return pairedLp.deposit(amountOut, address(this));
 }
```

## Attack walkthrough

1. The compounder holds 1,000 reward tokens. The reward token is not the pod LP reward token, and the pod is self-lending.
2. `processRewards` swaps those tokens 1:1 into the borrow token.
3. The function returns that amount instead of calling `deposit`.
4. `_swapPairedToPod` requires an fToken balance, reverts, and the try/catch keeps going.
5. The compounder holds 1,000 underlying, 0 fToken, and stakers hold 0 pod LP.

## Diagrams

```mermaid
flowchart TD
  A["Harvest swaps the reward into the borrow token"] --> B["Branch returns that underlying"]
  B --> C["No deposit into the lending pair"]
  C --> D["fToken swap reverts and is caught"]
  D --> E["Underlying is stuck and stakers get 0 pod LP"]
```

## Impact

Reward value that should have compounded into pod LP is frozen as the lending pair's underlying inside the aspTKN-style compounder. Stakers receive none of it. A later redemption of the pod does not see those tokens.

## Fix

**Deposit the swapped borrow token into the lending pair on the non-lpRewardsToken path.** When
the reward token is not `lpRewardsToken`, `_tokenToPairedLpToken` now hands the swapped
underlying to a new internal helper, `_depositIntoLendingPair`, on a self-lending pod, and returns
the fToken shares it gets back. Nothing else changes: no storage, no external interface, and the
`lpRewardsToken` branch is as before. This is the fix Peapods shipped in the fixes-review commit
listed in the report ([53ac764, `AutoCompoundingPodLp.sol` L265-L270](https://github.com/peapodsfinance/contracts/blob/53ac7647c3b64fc8a757145de68ee677510009f5/contracts/AutoCompoundingPodLp.sol#L265-L270)).

```diff
         if (address(token) != address(lpRewardsToken)) {
             amountOut = _swap(token, swapOutput, amountIn);
-            return amountOut; // @> VULN: self-lending path returns the underlying and never deposits it for fTokens
+            if (IS_PAIRED_LENDING_PAIR) {
+                amountOut = _depositIntoLendingPair(pairedLp, swapOutput, amountOut); // FIX: the underlying becomes fTokens
+            }
+            return amountOut;
         }
         amountOut = _swap(token, swapOutput, amountIn);
         swapOutput.approve(address(pairedLp), amountOut);
         amountOut = pairedLp.deposit(amountOut, address(this));
     }
 
+    function _depositIntoLendingPair(LendingPair lendingPair, ERC20 pairAsset, uint256 depositAmt)
+        internal
+        returns (uint256 shares)
+    {
+        pairAsset.approve(address(lendingPair), depositAmt);
+        shares = lendingPair.deposit(depositAmt, address(this));
+    }
```

**Why it stops the exploit.** The harm comes from returning the 1,000 swapped underlying as if it
were the paired LP token: the follow-up `_swapPairedToPod` finds no fTokens, reverts inside the
try/catch, and the underlying stays in the compounder. With the fix the 1,000 underlying is
deposited into the lending pair, the compounder holds 1,000 fTokens, the follow-up swap succeeds,
1,000 pod LP goes to the staker and `compounded` is 1,000. The run's check that 1,000 underlying
is stuck (`require(stuck == beforeUnderlying + 1000 ether, ...)`) therefore reverts with
`underlying stuck in the compounder` and the run is rolled back. Replaying the same harvest on the
same state afterwards compounds all 1,000 rewards and leaves 0 underlying behind.

**Provenance.** Pashov's recommendation: when `_token != _rewardsToken`, deposit the underlying
into the lending pair before returning. Peapods implemented it in commit 53ac764 (the report's
"fixes review" hash): the branch calls `_depositIntoLendingPair(_pairedLpToken, _swapOutputTkn,
_amountOut)` when `IS_PAIRED_LENDING_PAIR`, and the helper does `safeIncreaseAllowance` plus
`deposit` (the PoC's minimal ERC20 uses `approve`). In the same commit Peapods also moved the
existing `lpRewardsToken` branch onto the helper; that refactor does not touch this bug and is
left out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45984-c-02-for-self-lending-pairs-rewards-will-be-stuck-pashov-aud.sol](patch/src/test/45984-c-02-for-self-lending-pairs-rewards-will-be-stuck-pashov-aud.sol);
[test/45984-c-02-for-self-lending-pairs-rewards-will-be-stuck-pashov-aud_patch.sol](test/45984-c-02-for-self-lending-pairs-rewards-will-be-stuck-pashov-aud_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_self_lending_reward_underlying_is_stuck` (control, original code) | PASS: 1,000 underlying stuck in the compounder, 0 fToken, 0 pod LP to the staker, `compounded` 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `underlying stuck in the compounder`; the same harvest then gives the staker 1,000 pod LP, the compounder 1,000 fToken, 0 underlying stuck |
| `test_patched_bothRewardBranchesCompound` (functionality) | PASS: 400 rewards via the `lpRewardsToken` branch and 250 via the patched branch both compound (650 pod LP), no underlying or allowance left behind |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed compounder. "Go to the fix" stops on the `deposit` call inside
`_depositIntoLendingPair` that turns the swapped underlying into fTokens.

## Sources

- [AuditVault 45984](https://github.com/Auditware/AuditVault/blob/main/findings/45984-c-02-for-self-lending-pairs-rewards-will-be-stuck-pashov-aud.md)
- [Pashov Peapods review, 2024-11-16](https://github.com/pashov/audits/blob/master/team/md/Peapods-security-review_2024-11-16.md)
- Blamed function: `AutoCompoundingPodLp._tokenToPairedLpToken`, as quoted in that review
