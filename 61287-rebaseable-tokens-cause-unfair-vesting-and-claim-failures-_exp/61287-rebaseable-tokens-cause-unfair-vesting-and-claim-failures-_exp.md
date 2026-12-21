# CryptoLegacy: Vesting mixes a live rebasing balance with a stored total, so a rebase makes equal shares pay unequally

> **Vulnerability classes:** vuln/rebasing-token · vuln/accounting-drift · vuln/vesting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61287-rebaseable-tokens-cause-unfair-vesting-and-claim-failures-mi.md -->

## Root cause

`amountToDistribute = token.balanceOf(this) + totalClaimedAmount` adds a LIVE rebasing balance to a STORED non-rebasing running total. When the token rebases between two beneficiaries' claims, the distribution base shifts, so beneficiaries holding EQUAL shares end with UNEQUAL totals (1,125 vs 875) — a 250-token unfair disparity.

```solidity
        // total distributable = current live balance + everything already claimed.
        // On a rebasing token balanceOf() shifts while totalClaimedAmount does not,
        // so equal shares yield unequal payouts across claims.
        uint256 amountToDistribute = IRebaseToken(_token).balanceOf(address(this)) + totalClaimedAmount; // @>

```

## Why it's exploitable here

- The distribution base moves with every rebase because it is derived from `balanceOf`.
- `totalClaimedAmount` is a fixed running total, so the two terms are denominated inconsistently after a rebase.
- Two beneficiaries with identical fixed shares end up with different payouts purely from claim timing around a rebase.

## Attack path

```mermaid
flowchart TD
  A["Two beneficiaries hold equal 50% shares"] --> B["Beneficiary A claims (pre-rebase base)"]
  B --> C["Token rebases (balanceOf changes)"]
  C --> D["amountToDistribute mixes live balance + stored total"]
  D --> E["Beneficiary B claims on the shifted base"]
  E --> F["Equal shares → 250-token payout disparity"]
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `CryptoLegacyVesting`:

1. **Line 112** — **VULN.** amountToDistribute adds the rebasing balanceOf(this) to the non-rebasing totalClaimedAmount — the base moves with each rebase.
2. **Line 114** — vestedAmount = amountToDistribute * shares / BASE * vesting / BASE uses the distorted base.
3. **Line 115** — claimAmount = vestedAmount - claimed; a rebase between two equal-share claims produces a 250-token disparity.

## PoC

Registry (Foundry, local deploy — exploit path + a fixed-variant control):

```bash
cd 61287-rebaseable-tokens-cause-unfair-vesting-and-claim-failures-_exp
forge test -vv
```

Expected: both tests PASS — the exploit test claims around a rebase and asserts a 250-token disparity between equal-share beneficiaries; the fixed accounting keeps them equal. The browser EVM Playground is served at `/hacks/61287-rebaseable-tokens-cause-unfair-vesting-and-claim-failures-/`.

## Remediation

Track the total distributed amount independently of the live token balance; do not derive `amountToDistribute` from `balanceOf` of a rebasing token.

## Fix

**Account vesting claims in rebase-invariant shares.** `claim` now sets `amountToDistribute` to `sharesOf(this) + totalClaimedAmount` and pays with `transferShares`. `claimedAmount` and `totalClaimedAmount` keep their storage slots and now count shares. The `claim(address)` interface is unchanged. `CryptoLegacyVestingFixed` in the PoC file is unchanged.

```diff
     function claim(address _token) external {
-        // total distributable = current live balance + everything already claimed.
-        // On a rebasing token balanceOf() shifts while totalClaimedAmount does not,
-        // so equal shares yield unequal payouts across claims.
-        uint256 amountToDistribute = IRebaseToken(_token).balanceOf(address(this)) + totalClaimedAmount; // @>
+        // total distributable = remaining shares + shares already claimed.
+        // Share units do not move when the token rebases, unlike balanceOf().
+        // Equal beneficiary shares therefore stay equal across claims.
+        uint256 amountToDistribute = IRebaseToken(_token).sharesOf(address(this)) + totalClaimedAmount; // FIX: rebase-invariant shares
 
         uint256 vestedAmount = amountToDistribute * sharesBps[msg.sender] / BASE * vestingBps[msg.sender] / BASE;
         uint256 claimAmount = vestedAmount - claimedAmount[msg.sender];
 
         claimedAmount[msg.sender] += claimAmount;
         totalClaimedAmount += claimAmount;
 
-        require(IRebaseToken(_token).transfer(msg.sender, claimAmount), "transfer failed");
+        require(IRebaseToken(_token).transferShares(msg.sender, claimAmount), "transfer failed");
     }
```

**Why it stops the exploit.** A still claims 250 while 50% vested, then the token rebases x2. On the patched code B's claim uses a 1000e18 share pool, so B receives 500e18 shares (1000 tokens) and A later receives the remaining 250e18 shares (500 tokens). Each finishes with 1000 tokens, `disparity` is 0, and the marker mints 0. On the original code the same run paid A 1125 and B 875, a 250-token gap.

**Provenance.** MixBytes recommended entitlements from fixed shares so a rebase stays proportional across originally vested tokens ([finding 1](https://github.com/mixbytes/audits_public/blob/master/CryptoLegacy/CryptoLegacy/README.md#1-rebaseable-tokens-cause-unfair-vesting-and-claim-failures)). CryptoLegacy later capped a claim to the live balance and scaled claimed amounts on a negative rebase; `_tokenPrepareToDistribute` still rebuilds `amountToDistribute` from the live balance plus stored claimed tokens, so this positive-rebase split remains. MixBytes marked the finding fixed in [36c75d8](https://github.com/CryptoCust/cryptolegacy-contracts/commit/36c75d8528ac3685bf18196a03a01d5072d33644), which only renames an unrelated error. Applying each beneficiary's share to the remaining live balance alone would still leave A and B unequal after A's early claim, because A's already-claimed tokens also rebase. The patch uses the PoC token's share unit, the same accounting as `CryptoLegacyVestingFixed`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61287-rebaseable-tokens-cause-unfair-vesting-and-claim-failures-.sol](patch/src/test/61287-rebaseable-tokens-cause-unfair-vesting-and-claim-failures-.sol); [test/61287-rebaseable-tokens-cause-unfair-vesting-and-claim-failures-_patch.sol](test/61287-rebaseable-tokens-cause-unfair-vesting-and-claim-failures-_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_rebase_unfair_vesting` (control, original code) | PASS: A ends with 1125 tokens, B with 875, marker records 250 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: A and B each end with 1000 tokens, marker records 0 |
| `test_patched_equalSharesClaimFairly` (no rebase) | PASS: each 50% beneficiary claims 500 tokens and the pool is emptied |
| `test_patched_rebaseKeepsEqualSharesEqual` (same rebase timing) | PASS: after the x2 rebase both beneficiaries finish with 1000 tokens |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same claims against the fixed vesting contract. "Go to the fix" stops on B's post-rebase `claim`, where `amountToDistribute` is the share pool.

## References

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61287-rebaseable-tokens-cause-unfair-vesting-and-claim-failures-mi.md
