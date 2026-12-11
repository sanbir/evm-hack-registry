# Hyperlend: After the first successful collateral supply for a token

> **Vulnerability classes:** vuln/theft · vuln/locked-funds · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63922-h-01-deprecated-safeapprove-usage-blocks-collateral-approval.md -->

## Root cause

After the first successful collateral supply for a token, every later executeOperation() for that token reverts inside the deprecated SafeERC20.safeApprove (non-zero-to-non-zero allowance), permanently bricking collateral supply through this path (liveness DoS; 100e18 collateral un-suppliable per call, no funds stolen).

```solidity
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// FIXED contract: identical loop but with forceApprove() (the report's fix),
// which resets a non-zero allowance instead of reverting on it.
```

## Why it's exploitable here

After the first successful collateral supply for a token, every later executeOperation() for that token reverts inside the deprecated SafeERC20.safeApprove (non-zero-to-non-zero allowance), permanently bricking collateral supply through this path (liveness DoS; 100e18 collateral un-suppliable per call, no funds stolen).

## Attack path

```mermaid
flowchart TD
  S0["Address low-level call helper"]
  S1["Forward to call-with-value overload"]
  S2["Require call target has code"]
  S3["safeApprove non-zero allowance guard"]
  S4["Optional-return bool call helper"]
  H["After the first successful collateral supply for a token, every later "]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L92** — Address low-level call helper: Setup: OpenZeppelin `Address.functionCallWithValue`, the low-level call primitive that SafeERC20 uses to send the approve.
2. **L93** — Forward to call-with-value overload: Setup: the 3-arg overload forwards to the full helper with a default revert string; plumbing behind `safeApprove`.
3. **L143** — Require call target has code: Setup: `Address` reverts unless the approve target is a contract before making the low-level call.
4. **L197** — safeApprove non-zero allowance guard: The deprecated `safeApprove` requires the new value be 0 or the current allowance be 0 — a non-zero-to-non-zero approve reverts here.
5. **L250** — Optional-return bool call helper: Setup: SafeERC20 helper that calls a token and tolerates non-standard ERC20s that return no bool.
6. **L366** — Fixed collateral executor contract: Setup: the patched executor that resets or uses `forceApprove` instead of the `safeApprove` that bricks re-supply.
7. **L372** — Store lending pool address: Setup: constructor wires the lending `pool` this executor supplies collateral into.

## Fix

**Approve the pool with forceApprove instead of the deprecated safeApprove.** In the collateral
loop of `executeOperation`, `token.safeApprove(address(pool), type(uint256).max)` becomes
`token.forceApprove(address(pool), type(uint256).max)`. That one call is the only change: the
storage layout, the interface and the rest of the loop are as before, and `forceApprove` is
already part of the OpenZeppelin v4.9 `SafeERC20` the contract uses.

```diff
             //transfer tokens from the caller & approve pool contract to spend them
             token.safeTransferFrom(msg.sender, address(this), amount);
-            token.safeApprove(address(pool), type(uint256).max); // @> deprecated safeApprove reverts once allowance is non-zero, permanently bricking collateral supply for this token
+            token.forceApprove(address(pool), type(uint256).max); // FIX: forceApprove sets the allowance whatever its current value (resets to 0 first if the token requires it)
 
             //supply tokens on behalf of the msg.sender
             pool.supply(address(token), amount, msg.sender, 0);
```

**Why it stops the exploit.** The DoS needs the second `executeOperation` for a token to revert
on the approve: after the first supply the executor's allowance to the pool is
`max - 100e18`, and `safeApprove` refuses any non-zero to non-zero change.
`forceApprove` has no such check. It calls `approve(pool, max)` directly and, only if the token
rejects that, resets the allowance to 0 and approves again. On the patched code the second
100e18 supply goes through and the pool escrows 200e18. The PoC's `run()` requires the second
call to have reverted, so it now reverts with `expected second collateral supply to revert (DoS)`
and no BRICKED-COLLATERAL is recorded at the sink.

**Provenance.** Pashov Audit Group's recommendation in the
[Hyperlend Utils review](https://github.com/pashov/audits/blob/master/team/md/Hyperlend-security-review_2025-11-21.md)
(H-01): use `forceApprove()` instead of `safeApprove()`. The report marks the finding Resolved and
lists fix-review commit `5b58ed5` of `hyperlendx/hyperlend-utils`, but that repository is not
public, so the shipped change could not be checked. The patch applies the recommendation to the
one call.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63922-h-01-deprecated-safeapprove-usage-blocks-collateral-approval.sol](patch/src/test/63922-h-01-deprecated-safeapprove-usage-blocks-collateral-approval.sol);
[test/63922-h-01-deprecated-safeapprove-usage-blocks-collateral-approval_patch.sol](test/63922-h-01-deprecated-safeapprove-usage-blocks-collateral-approval_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_safeApproveBricksSecondCollateralSupply` (control, original code) | PASS: first supply ok, residual allowance `max - 100e18`, second supply reverts with `SafeERC20: approve from non-zero to non-zero allowance`, 100e18 marked at the sink |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `expected second collateral supply to revert (DoS)`; 0 marked at the sink; on the Exploit's own executor both 100e18 supplies go through and the vault holds 200e18 |
| `test_patched_repeatedCollateralSupplyWorks` (functionality) | PASS: two calls of four actions (the same token twice in one call, a second token, and a USDT-style token whose `approve` rejects non-zero to non-zero) all supply; nothing is left in the executor |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed executor. "Go to the fix" jumps to the step where the second `executeOperation`'s
approve now goes through.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63922-h-01-deprecated-safeapprove-usage-blocks-collateral-approval_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **After the first successful collateral supply for a token, every later executeOperation() for that token reverts inside the deprecated SafeER**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
