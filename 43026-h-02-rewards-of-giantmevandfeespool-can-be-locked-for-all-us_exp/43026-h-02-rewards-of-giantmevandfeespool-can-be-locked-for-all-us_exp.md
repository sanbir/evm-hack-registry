# Stakehouse Protocol: A malicious LP holder uses GiantLP's unprotected ERC20 transfer to move LP into the GiantM

> **Vulnerability classes:** vuln/locked-funds · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/43026-h-02-rewards-of-giantmevandfeespool-can-be-locked-for-all-us.md -->

## Root cause

A malicious LP holder uses GiantLP's unprotected ERC20 transfer to move LP into the GiantMevAndFeesPool itself; the pool's self-held share stays in totalSupply so a fixed slice of every subsequent MEV/fee reward accrues to a phantom pool share that no code path can ever distribute, permanently freezing that ETH (40 ETH locked in the PoC) while honest LPs' total claimable rewards strictly decrease 

```solidity
        return address(this).balance + totalClaimed;
    }

    /// @notice Allow the contract to receive ETH
    receive() external payable {}
}
```

## Why it's exploitable here

A malicious LP holder uses GiantLP's unprotected ERC20 transfer to move LP into the GiantMevAndFeesPool itself; the pool's self-held share stays in totalSupply so a fixed slice of every subsequent MEV/fee reward accrues to a phantom pool share that no code path can ever distribute, permanently freezing that ETH (40 ETH locked in the PoC) while honest LPs' total claimable rewards strictly decrease from 100 to 60.

## Attack path

```mermaid
flowchart TD
  S0["Pool can hold its own LP"]
  S1["Claim rewards by LP balance"]
  S2["Accrue ETH per LP share"]
  S3["Total rewards feeding the split"]
  S4["Per-user reward from LP balance"]
  H["A malicious LP holder uses GiantLP's unprotected ERC20 transfer to mov"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x8ea53755a6…`:

1. **L311** — Pool can hold its own LP: `GiantMevAndFeesPoolBase` splits MEV/fee rewards by LP balance — including any LP transferred to the pool's own address.
2. **L317** — Claim rewards by LP balance: `claimRewards` pays each holder pro-rata to their LP, but no code path ever claims for the pool's self-held share.
3. **L329** — Accrue ETH per LP share: `updateAccumulatedETHPerLP` spreads rewards across `totalSupply`, so the pool's self-held LP silently earns an undistributable slice.
4. **L364** — Total rewards feeding the split: `totalRewardsReceived` is the numerator divided across all LP — including the phantom self-held share that can never be paid out.
5. **L371** — Per-user reward from LP balance: Entitlement is `accumulatedETHPerLPShare * balanceOf(user)`; the pool's own balance yields a share with no owner, locking that ETH.
6. **L384** — Deploy the unprotected LP token: The pool deploys `GiantLP`, whose plain ERC20 `transfer` has no guard against sending LP to the pool's own address — the root enabler.
7. **L401** — Setup: LP token decimals: Setup: `GiantLP` fixes 18 decimals — boilerplate of the LP token whose missing transfer-guard enables the reward freeze.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 43026-h-02-rewards-of-giantmevandfeespool-can-be-locked-for-all-us_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A malicious LP holder uses GiantLP's unprotected ERC20 transfer to move LP into the GiantMevAndFeesPool itself; the pool's self-held share s**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Reject the pool as recipient of its own LP in the transfer hook.** `GiantMevAndFeesPool.beforeTokenTransfer`, the hook `GiantLP` calls before every transfer, now requires `_to != address(this)`, so a holder cannot park LP on the pool. Storage layout and the external interface stay the same; deposits, burns and user-to-user transfers still work. In the patched copy the two `@>` comments on `GiantLP`'s hook calls are reworded because they no longer describe the code.

```diff
     function beforeTokenTransfer(address _from, address _to, uint256) external {
         require(msg.sender == address(lpTokenETH), "Caller is not giant LP");
+        require(_to != address(this), "GiantMevAndFeesPool: cannot hold own LP"); // FIX: the pool must never become an LP holder of its own token
         updateAccumulatedETHPerLP();
```

**Why it stops the exploit.** The attack's key step is `transfer(pool, 40 LP)`. `GiantLP` forwards it to the pool's hook, which now reverts with `GiantMevAndFeesPool: cannot hold own LP`; `run()` unwinds, the pool never holds LP, and none of the 40 ETH that the original run left locked is stranded. The two deposits pass the same check because their recipients are the victim and the attacker.

**Provenance.** Code4rena H-02 ([report](https://code4rena.com/reports/2022-11-stakehouse), [finding](https://github.com/code-423n4/2022-11-stakehouse-findings/issues/33), sponsor confirmed, no fix linked) recommended protecting GiantLP's inherited ERC20 transfer, because it reaches the pool's before/after hooks unchecked. The later `stakehouse-dev/lsd-contracts` code still accepts the pool as a GiantLP recipient (its `GiantLP` only adds `_from != _to` and a minimum amount), so it is not a drop-in patch. The guard sits in the hook every GiantLP transfer passes through; with the pool as GiantLP's hook processor it is equivalent to the PoC's `GiantLPFixed` recipient check.

**Verified with Foundry.** The patched copy is [patch/src/test/43026-h-02-rewards-of-giantmevandfeespool-can-be-locked-for-all-us.sol](patch/src/test/43026-h-02-rewards-of-giantmevandfeespool-can-be-locked-for-all-us.sol); [test/43026-h-02-rewards-of-giantmevandfeespool-can-be-locked-for-all-us_patch.sol](test/43026-h-02-rewards-of-giantmevandfeespool-can-be-locked-for-all-us_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_selfHeldLP_locksRewardsForever` (control, original code) | PASS: victim claims 60 ETH, 40 ETH locked in the pool |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `GiantMevAndFeesPool: cannot hold own LP`; locked amount and SINK marker stay 0 |
| `test_patched_honestDepositsTransfersAndClaimsStillWork` (functionality) | PASS: transfer to the pool reverts; user-to-user transfer works; 70/30 split of 100 ETH is paid in full |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops in `GiantMevAndFeesPool` on the new `require` in `beforeTokenTransfer`, during the attacker's transfer into the pool.
