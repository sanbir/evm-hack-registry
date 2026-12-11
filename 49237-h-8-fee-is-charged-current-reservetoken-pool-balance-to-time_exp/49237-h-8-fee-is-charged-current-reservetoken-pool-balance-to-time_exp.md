# Plaza: a year of fees is charged on the balance after the deposit

> **Vulnerability classes:** `vuln/logic/fee-calculation` · `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49237-h-8-fee-is-charged-current-reservetoken-pool-balance-to-time.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Beneficiary takes 10.10 tokens. The fair fee on a 10 token year is 0.10. The extra 10 comes from a deposit made at the end |
| **Vulnerable contract** | `Pool.getFeeAmount` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Fee uses the current balance for the whole elapsed time |

## TL;DR

`getFeeAmount` is `balance * fee * timeSinceLastClaim / (PRECISION * SECONDS_PER_YEAR)`. `fee` is 1e16, one percent, and `PRECISION` is 1e18. The pool holds 10 tokens for a year. An LP then deposits 1000 and the beneficiary calls `claimFees` without an accrual on the old balance. The fee is 1 percent of 1010, which is 10.10, instead of 1 percent of 10, which is 0.10. Claiming first, then depositing, charges 0.10 and leaves the new deposit with a zero fee.

## Background

Sherlock's December 2024 Plaza Finance contest, issue 842. `Pool.claimFees` and `getFeeAmount` charge from `lastFeeClaimTime` to now against `reserveToken.balanceOf` at the moment of the claim. `create` and `redeem` change that balance without claiming. The team fixed it in Convexity-Research/plaza-evm pull 164 by accruing inside those flows.

## The vulnerable code

```solidity
function getFeeAmount() public view returns (uint256) {
    return (reserveToken.balanceOf(address(this)) * fee * (block.timestamp - lastFeeClaimTime)) / (PRECISION * SECONDS_PER_YEAR); // @> VULN
}
```

The fix is to call `claimFees` at the start of `create` and `redeem`, while the balance is still the pre-change amount, and to reset `lastFeeClaimTime`.

## Root cause

The fee integral uses one balance sample for the whole interval. Any token that arrives at the end of the interval is priced as if it had been there from the start.

## Preconditions

- `lastFeeClaimTime` is 365 days before this block. `fee` is 1 percent.
- The pool holds 10 reserve tokens across that year.
- An LP deposits 1000, and the beneficiary claims before anyone accrues on the old balance.

## Attack walkthrough

1. `arm` sets `lastFeeClaimTime` to this block minus 365 days. The 10 token balance is already on the pool.
2. The LP's `create` pulls 1000 tokens. No fee is checkpointed.
3. `claimFees` reads a balance of 1010 and a full year. The fee is 10.10 tokens.
4. Those 10.10 tokens are transferred to the beneficiary.
5. The control claims while the balance is still 10, collects 0.10, then accepts the deposit. A second `getFeeAmount` is 0 because no time has passed.

## Diagrams

```mermaid
flowchart TD
    A["Pool holds 10 tokens for a year"] --> B["LP deposits 1000 at the end of the year"]
    B --> C["VULN getFeeAmount uses the new 1010 balance"]
    C --> D["Fee is 10.10 instead of 0.10"]
    D --> E["Beneficiary receives 10.10"]
    E --> F["10 tokens of the fresh deposit paid a year of fees"]
```

## Impact

The beneficiary extracts 10.10 reserve tokens. 10 of that is the overcharge on capital that was not in the pool during the year, taken from the LP who just deposited 1000. The control collects only the 0.10 that the 10 token balance actually owes.

## Fix

**Settle the fee on the old balance before a deposit changes it.** `create` now calls a new
internal `_accrueFees()` before it pulls the deposit. `_accrueFees` charges the time since
`lastFeeClaimTime` on the balance as it still is, pays that to `feeBeneficiary` and restarts the
clock. `getFeeAmount`, `claimFees`, the storage layout and the external interface are unchanged.

```diff
     function create(uint256 amount) external {
+        _accrueFees(); // FIX: charge the elapsed time on the balance that was in the pool, before it changes
         require(reserveToken.transferFrom(msg.sender, address(this), amount), "pull"); // [S3]
     }
 
@@
     function getFeeAmount() public view returns (uint256) {
-        // @> VULN: [S2] current balance, not the balance that was in the pool over the elapsed year.
-        // FIX: call claimFees inside create and redeem, before the balance changes.
+        // Current balance: correct once every balance change settles the fee first (create calls _accrueFees).
+        // Since the last settlement the balance has not changed, so it was in the pool the whole time.
         return (reserveToken.balanceOf(address(this)) * fee * (block.timestamp - lastFeeClaimTime)) / (PRECISION * SECONDS_PER_YEAR);
     }
+
+    /// FIX: settle the fee owed on the current balance and restart the clock. Called before the balance changes.
+    function _accrueFees() internal {
+        uint256 feeAmount = getFeeAmount();
+        lastFeeClaimTime = block.timestamp;
+        if (feeAmount != 0) require(reserveToken.transfer(feeBeneficiary, feeAmount), "fee");
+    }
```

**Why it stops the exploit.** The overcharge needs the 1000 token deposit to land before the year
is priced. With the fix, the deposit itself settles the year first: `getFeeAmount` reads the 10
tokens still in the pool, 0.10 goes to the beneficiary, and `lastFeeClaimTime` moves to the
deposit's block. When the beneficiary claims right after the deposit, 1009.90 tokens times zero
elapsed seconds is 0, so `claimFees` reverts with `NoFeesToClaim`. The run is rolled back: the
beneficiary holds 0, the LP keeps its 1000 and the pool its 10. Replayed step by step, the
beneficiary receives 0.10 for the year, not 10.10.

**Provenance.** Sherlock issue 842 recommends calling `claimFees` inside `_create` and `_redeem`.
Sherlock lists the fix as Convexity-Research/plaza-evm pull 164. That repository is private, so
we could not read the shipped diff. Calling `claimFees` as written would revert for every
depositor: only the fee beneficiary may call it, it reverts when the fee is zero, and it is
`nonReentrant`. The patch therefore adds an internal `_accrueFees()` that does the same
accounting without the caller check or the zero revert. This PoC's pool has no `redeem`. A full
fix would make the same call at the start of `redeem`, which also covers the undercharge case in
the finding.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49237-h-8-fee-is-charged-current-reservetoken-pool-balance-to-time.sol](patch/src/test/49237-h-8-fee-is-charged-current-reservetoken-pool-balance-to-time.sol);
[test/49237-h-8-fee-is-charged-current-reservetoken-pool-balance-to-time_patch.sol](test/49237-h-8-fee-is-charged-current-reservetoken-pool-balance-to-time_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_overcharges_fresh_deposit` (control, original code) | PASS: the beneficiary takes 10.10 for a 10 token year |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `NoFeesToClaim`. Beneficiary 0, LP 1000, pool 10. Step by step: 0.10 paid at the deposit, pool 1009.90, fee then 0 |
| `test_patched_feesAccrueOnEachBalance` (functionality) | PASS: year 1 pays 0.10 on 10, year 2 pays 10.099 on 1009.90 via `claimFees`. The caller check and the zero-fee revert still hold, and a deposit with no elapsed time pays no fee |
| `test_patched_claimThenDepositUnchanged` (functionality) | PASS: the PoC's fair path (claim, then deposit) still pays 0.10 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed pool. "Go to the fix" stops where the deposit reads the fee while the
pool still holds 10 tokens.

## How to reproduce

```bash
cd 49237-h-8-fee-is-charged-current-reservetoken-pool-balance-to-time_exp
forge test -vv
```

`test_exploit_overcharges_fresh_deposit` asserts a 10.10 token fee. `test_control_claim_before_deposit_charges_0_10` asserts the 0.10 accrual and a zero fee after the deposit. Output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49237-h-8-fee-is-charged-current-reservetoken-pool-balance-to-time.md
- Sherlock issue 842: https://github.com/sherlock-audit/2024-12-plaza-finance-judging/issues/842
- Pool.sol: https://github.com/sherlock-audit/2024-12-plaza-finance/blob/14a962c52a8f4731bbe4655a2f6d0d85e144c7c2/plaza-evm/src/Pool.sol
- Fix: https://github.com/Convexity-Research/plaza-evm/pull/164
