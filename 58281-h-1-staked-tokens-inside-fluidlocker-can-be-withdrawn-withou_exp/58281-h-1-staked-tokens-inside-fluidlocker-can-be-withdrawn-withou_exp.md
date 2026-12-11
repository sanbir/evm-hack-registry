# Superfluid Locker — Staked tokens inside FluidLocker can be withdrawn without Unstake

> **Vulnerability classes:** cross-contract-state-consistency · variant · staking integrity

> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork.
> [output.txt](output.txt) · [test/58281-…sol](test/58281-h-1-staked-tokens-inside-fluidlocker-can-be-withdrawn-withou.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58281-h-1-staked-tokens-inside-fluidlocker-can-be-withdrawn-withou.md -->
<!-- date: 2025-06 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/dex` · `sector/staking` · `platform/sherlock` · `severity/high` · genome: `cross-contract-state-consistency` · `variant`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — phantom stake accrues reward units after tokens left the locker |
| **Protocol** | Superfluid Locker System — `FluidLocker.provideLiquidity` |
| **Vulnerable code** | `provideLiquidity` never checks `supAmount <= getAvailableBalance()` |
| **Bug class** | Missing available-balance validation / double-use of staked funds |
| **Finding** | Sherlock 2025-06-superfluid-locker-system · H-1 · #58281 · newspacexyz et al. |
| **Report** | [judging issue #177](https://github.com/sherlock-audit/2025-06-superfluid-locker-system-judging/issues/177) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/58281-h-1-staked-tokens-inside-fluidlocker-can-be-withdrawn-withou.md) |
| **Fix** | [superfluid-finance/fluid#26](https://github.com/superfluid-finance/fluid/pull/26) — require available balance |
| **Compiler** | `^0.8.24` (PoC) |
| **Repo** | `sherlock-audit/2025-06-superfluid-locker-system@d8beaeed` |

---

## TL;DR

1. Owner stakes all FLUID in the locker (`_stakedBalance = balance`).
2. `provideLiquidity(supAmount)` does **not** check available balance — staked tokens leave to Uniswap.
3. After tax-free `withdrawLiquidity`, FLUID is at the owner; `_stakedBalance` still full.
4. Staking reward units keep accruing on phantom stake; `getAvailableBalance` underflows.

## Vulnerable code

```solidity
function provideLiquidity(uint256 supAmount) external payable {
    // missing: require(supAmount <= getAvailableBalance());
    // ...
    NONFUNGIBLE_POSITION_MANAGER.mint(..., supAmount, ...); // @> VULN
}
```

## Root cause

Stake accounting (`_stakedBalance`) is independent of the FLUID path used by `provideLiquidity`. Only `stake`/`unstake` touch the stake counter; LP paths move the actual tokens.

## Preconditions

- Locker holds FLUID and has a locker owner.
- Owner can stake and call `provideLiquidity` / `withdrawLiquidity`.

## Attack walkthrough

1. Fund locker with 100 FLUID; stake all 100.
2. `provideLiquidity(100)` — tokens leave despite being staked.
3. Tax-free withdraw (delay reduced to 0 in synthetic) returns FLUID to owner.
4. `getStakedBalance() == 100` while locker balance is 0.

## Diagrams

```mermaid
sequenceDiagram
  participant Owner
  participant Locker as FluidLocker
  participant NPM as PositionManager
  Owner->>Locker: stake 100
  Note over Locker: staked=100 available=0
  Owner->>Locker: provideLiquidity 100
  Locker->>NPM: mint pulls 100 FLUID
  Note over Locker: staked still 100 balance 0
  Owner->>Locker: withdrawLiquidity
  Locker->>Owner: transfer 100 FLUID
  Note over Locker: phantom stake 100 remains
```

## Impact

Unbounded phantom stake corrupts the staker reward distribution; free points dominate future reward shares.

## Fix

**Require provideLiquidity's FLUID to come from the locker's available (unstaked) balance.**
`provideLiquidity` now reverts with `INSUFFICIENT_AVAILABLE_BALANCE` when `supAmount` is larger
than `getAvailableBalance()` (the locker's FLUID balance minus `_stakedBalance`). The check reuses
the locker's existing error; storage layout and the external interface are unchanged. This is the
fix Superfluid shipped ([superfluid-finance/fluid#26](https://github.com/superfluid-finance/fluid/pull/26)).

```diff
         // Get the amount of paired asset tokens in the locker
         uint256 ethLPAmount = MockWETH(payable(weth)).balanceOf(address(this));
 
-        // FIX: require(supAmount <= getAvailableBalance(), "insufficient available");
-        // Missing check above lets staked FLUID leave via the mint below.
+        // Ensure that the locker has enough available balance to provide liquidity
+        if (getAvailableBalance() < supAmount) revert INSUFFICIENT_AVAILABLE_BALANCE(); // FIX: staked FLUID cannot be LP'd
 
         // Approve + create position (mock NPM pulls both tokens)
         MockWETH(payable(weth)).approve(address(NONFUNGIBLE_POSITION_MANAGER), ethLPAmount);
```

**Why it stops the exploit.** The attack stakes all 100 FLUID and then hands the same 100 FLUID
to the position manager. With the fix, `provideLiquidity` sees an available balance of 0 < 100
and reverts before any FLUID is pulled. The revert unwinds the whole run, stake included: the
owner receives 0 FLUID, `_stakedBalance` stays 0 and no LP position exists. Unstaked FLUID can
still be LP'd as before.

**Provenance.** The Sherlock mitigation (validate `supAmount` against `getAvailableBalance()`)
and Superfluid's fix in fluid PR #26 (merge commit `ff8a4f5`) are the same check. Superfluid
placed it after the pump and before reading the paired-asset balance; this reduced
`provideLiquidity` has no pump, so the check replaces the two comment lines that already marked
the spot, two lines after the paired-asset read. It still runs before any FLUID leaves the locker.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58281-h-1-staked-tokens-inside-fluidlocker-can-be-withdrawn-withou.sol](patch/src/test/58281-h-1-staked-tokens-inside-fluidlocker-can-be-withdrawn-withou.sol);
[test/58281-h-1-staked-tokens-inside-fluidlocker-can-be-withdrawn-withou_patch.sol](test/58281-h-1-staked-tokens-inside-fluidlocker-can-be-withdrawn-withou_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_withdrawWithoutUnstake` (control, original code) | PASS: locker empty, owner holds the 100 FLUID, `getStakedBalance()` still 100e18, `getAvailableBalance()` underflows |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `INSUFFICIENT_AVAILABLE_BALANCE`; owner 0 FLUID, staked 0, no position |
| `test_patched_provideLiquidityAfterUnstakeWorks` (the protocol's regression flow) | PASS: LP with staked FLUID reverts; after `unstake(100)` the same 100 FLUID is LP'd and withdrawn tax-free to the owner with the 1 ETH |
| `test_patched_provideLiquidityWithAvailablePartOnly` (partial stake) | PASS: with 60 staked, LP of 40 FLUID + 1 wei reverts, LP of 40 works; 60 FLUID stay staked in the locker |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed locker. "Go to the fix" stops on the new available-balance check
in `provideLiquidity`, where the attack reverts.

## Sources

- [AuditVault #58281](https://github.com/Auditware/AuditVault/blob/main/findings/58281-h-1-staked-tokens-inside-fluidlocker-can-be-withdrawn-withou.md)
- [Sherlock judging #177](https://github.com/sherlock-audit/2025-06-superfluid-locker-system-judging/issues/177)
- [FluidLocker.sol@d8beaeed](https://github.com/sherlock-audit/2025-06-superfluid-locker-system/blob/d8beaeed47f766659a1600a87372a7905109aa3c/fluid/packages/contracts/src/FluidLocker.sol)
