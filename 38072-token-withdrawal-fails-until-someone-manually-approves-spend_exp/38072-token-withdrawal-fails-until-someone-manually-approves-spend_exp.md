# Tadle: maker refunds revert until someone approves the capital pool

> **Vulnerability classes:** `vuln/dos/frozen-funds` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/38072-token-withdrawal-fails-until-someone-manually-approves-spend.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1200000 tokens stay in the capital pool. The maker receives 0 |
| **Vulnerable contract** | `TokenManager.withdraw` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Missing allowance before `transferFrom` the capital pool |

## TL;DR

`TokenManager.withdraw` credits a maker refund and then pulls the tokens from the capital pool. The ERC20 branch never checks allowance and never calls `capitalPool.approve`. With a fresh token the pull reverts, so the maker cannot withdraw until somebody approves TokenManager by hand.

## Background

CodeHawks Tadle contest, August 2024, reported by p0wd3r. The contest trace shows `transferFrom` reverting `ERC20InsufficientAllowance` for `1200000000000000000000000` units, then `TransferFailed`. `_transfer` already approves the pool when allowance is zero. `withdraw` skips that helper and calls `_safe_transfer_from` directly. The amount in this run is that same 1.2e24.

## The vulnerable code

```solidity
_safe_transfer_from(_tokenAddress, pool, msg.sender, claimAbleAmount); // @> VULN
```

The inner call is `token.transferFrom(capitalPool, maker, amount)` while allowance is 0.

```diff
  address pool = capitalPoolAddr;
+ if (IERC20(_tokenAddress).allowance(pool, address(this)) == 0) {
+     ICapitalPool(pool).approve(_tokenAddress);
+ }
  _safe_transfer_from(_tokenAddress, pool, msg.sender, claimAbleAmount);
```

## Root cause

The withdraw path assumes the capital pool has already approved TokenManager. Nothing in this function creates that approval, and a new whitelisted token starts at allowance 0.

## Preconditions

- The capital pool holds the token.
- TokenManager's allowance on that token is 0.
- The maker's claimable balance is non-zero. This run uses balance type 4, the maker-refund bucket from the trace.

## Attack walkthrough

1. The maker is credited 1200000 tokens. The tokens sit in the pool.
2. Allowance of TokenManager on the pool is 0.
3. The maker calls `withdraw`. The claimable amount is the full refund.
4. `transferFrom` reverts. The maker's wallet stays at 0 and the pool still holds 1200000 tokens.

## Diagrams

```mermaid
flowchart TD
    A["Maker is credited a refund held by the capital pool"] --> B["TokenManager allowance on that token is 0"]
    B --> C["Maker calls withdraw"]
    C --> D["VULN: transferFrom the pool with no prior approve"]
    D --> E["TransferFailed"]
    E --> F["1200000 tokens stay in the pool and the maker receives 0"]
    B --> G["Control calls capitalPool.approve when allowance is 0"]
    G --> H["Control withdraw pays the maker and empties the pool"]
```

## Impact

For a newly whitelisted token, every maker refund reverts until an outside caller approves TokenManager. The 1200000 token refund in this run never leaves the capital pool.

## Remediation

Before the pull, if allowance is 0, call `capitalPool.approve(token)`, which is what `TokenManagerFixed.withdraw` does. The control then pays the full refund.

## Fix

**Have the capital pool approve TokenManager before withdraw pulls the refund.** In the ERC20
branch of `withdraw`, TokenManager reads its allowance on the capital pool and, when it is 0,
calls `capitalPool.approve(token)` before `_safe_transfer_from`. The blamed call itself is
unchanged; the storage layout and the interface are as before.

```diff
         } else {
-            _safe_transfer_from(_tokenAddress, pool, msg.sender, claimAbleAmount); // @> VULN: ERC20 withdraw skips the allowance check and capitalPool.approve // S5
-            // FIX: if (IERC20(token).allowance(capitalPoolAddr, address(this)) == 0) ICapitalPool(capitalPoolAddr).approve(token);
+            if (ERC20Mini(_tokenAddress).allowance(pool, address(this)) == 0) CapitalPool(pool).approve(_tokenAddress); // FIX: get the pool's approval first
+            _safe_transfer_from(_tokenAddress, pool, msg.sender, claimAbleAmount); // S5
         }
         userTokenBalanceMap[msg.sender][_tokenAddress][_tokenBalanceType] = 0;
```

**Why it stops the exploit.** The refund got stuck because `transferFrom(pool, maker, 1200000
tokens)` ran with an allowance of 0. With the fix, the first withdraw of a fresh token sees the 0
allowance, has the pool approve TokenManager for the maximum, and the pull then pays the maker the
full 1200000 tokens and clears the claimable balance. The run's check that the refund is stuck
(`require(!withdrew && stuck)`) reverts with `not stuck`. Replaying the same steps after that
revert, the maker receives 1200000 tokens and the pool is left with 0.

**Provenance.** The finding's recommendation (p0wd3r, CodeHawks Tadle, August 2024): check
`allowance(capitalPoolAddr, address(this))` in `withdraw` and call
`ICapitalPool(capitalPoolAddr).approve(token)` when it is 0. No public Tadle fix commit was found;
only the contest snapshot ([Cyfrin/2024-08-tadle](https://github.com/Cyfrin/2024-08-tadle)) and
auditor forks are on GitHub. The patch passes the token address to `approve`, as
`CapitalPool.approve` expects; the contest's `_transfer` helper passes `address(this)` there,
which is a separate finding.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/38072-token-withdrawal-fails-until-someone-manually-approves-spend.sol](patch/src/test/38072-token-withdrawal-fails-until-someone-manually-approves-spend.sol);
[test/38072-token-withdrawal-fails-until-someone-manually-approves-spend_patch.sol](test/38072-token-withdrawal-fails-until-someone-manually-approves-spend_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_withdraw_reverts_until_allowance` (control, original code) | PASS: withdraw fails, the pool keeps 1200000 tokens, the maker gets 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `not stuck`; the same steps replayed pay the maker 1200000 tokens, the pool ends at 0 and TokenManager's allowance is the maximum |
| `test_patched_withdrawPaysEachMakerOnce` (functionality) | PASS: two makers are paid 100 and 200 tokens, the second reusing the approval; a repeat withdraw and a zero-balance withdraw pay nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed TokenManager. "Go to the fix" stops on the allowance check that has the
pool approve TokenManager before the pull.

## How to reproduce

```bash
cd 38072-token-withdrawal-fails-until-someone-manually-approves-spend_exp
forge test -vv
```

`test_exploit_withdraw_reverts_until_allowance` asserts the withdraw fails and the pool still holds 1200000 tokens. `test_control_approve_lets_withdraw_succeed` asserts the approve-then-pull pays the caller. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/38072-token-withdrawal-fails-until-someone-manually-approves-spend.md
- Contest: https://codehawks.cyfrin.io/c/2024-08-tadle
- Blamed source: https://github.com/Cyfrin/2024-08-tadle/blob/04fd8634701697184a3f3a5558b41c109866e5f8/src/core/TokenManager.sol
