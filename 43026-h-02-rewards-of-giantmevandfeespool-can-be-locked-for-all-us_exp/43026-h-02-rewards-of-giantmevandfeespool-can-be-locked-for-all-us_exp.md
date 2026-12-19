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

**Reject GiantLP transfers whose recipient is the pool.** `GiantLP._beforeTokenTransfer` now requires `_to != pool`, so a holder cannot park LP on `GiantMevAndFeesPool`. Storage layout and the external interface stay the same; user-to-user transfers still work. This is the mitigation Code4rena recommended for H-02 ([report](https://code4rena.com/reports/2022-11-stakehouse)): protect GiantLP's inherited ERC20 transfer so the pool hooks cannot be driven into a self-hold.

```diff
     function _beforeTokenTransfer(address _from, address _to, uint256 _amount) internal virtual override {
+        // FIX: the pool must never become an LP holder of its own token.
+        require(_to != pool, "GiantLP: cannot transfer to pool");
         if (address(transferHookProcessor) != address(0)) ITransferHookProcessor(transferHookProcessor).beforeTokenTransfer(_from, _to, _amount); // @> unprotected transfer hook: any holder may move LP anywhere, including into the pool itself
     }
```

**Why it stops the exploit.** The attack's key step is `transfer(pool, 40 LP)`. With the guard that call reverts with `GiantLP: cannot transfer to pool`, `run()` unwinds, the pool never holds LP, and the 40 ETH that the original run left locked stays claimable. Honest deposits still mint LP, and a 60/40 split of 100 ETH still pays 60 and 40.

**Provenance.** Code4rena H-02 ([finding](https://github.com/code-423n4/2022-11-stakehouse-findings/issues/33), sponsor confirmed) recommended protecting GiantLP and LPToken inherited transfers. The later `stakehouse-dev/lsd-contracts` rewrite still allows GiantLP to move to the pool and changes reward accounting, so it is not a drop-in patch for this reduction. The check matches the PoC's existing `GiantLPFixed` negative control, applied on `GiantLP` itself.

**Verified with Foundry.** The patched copy is [patch/src/test/43026-h-02-rewards-of-giantmevandfeespool-can-be-locked-for-all-us.sol](patch/src/test/43026-h-02-rewards-of-giantmevandfeespool-can-be-locked-for-all-us.sol); [test/43026-h-02-rewards-of-giantmevandfeespool-can-be-locked-for-all-us_patch.sol](test/43026-h-02-rewards-of-giantmevandfeespool-can-be-locked-for-all-us_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_selfHeldLP_locksRewardsForever` (control, original code) | PASS: victim claims 60 ETH, 40 ETH locked in the pool |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `GiantLP: cannot transfer to pool`; locked amount and SINK marker stay 0 |
| `test_patched_honestDepositsTransfersAndClaimsStillWork` (functionality) | PASS: transfer to the pool reverts; user-to-user transfer works; 70/30 split of 100 ETH is paid in full |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed GiantLP. "Go to the fix" stops on the `doTransfer` into the pool that now reverts.
