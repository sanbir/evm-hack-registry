# ELFI: pool value ignores open funding

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/logic/price-calculation · vuln/defi/sandwich-attack

> **Reproduction:** local synthetic. `getPoolIntValue` is the audited sum. No fork and no warp.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/34765-h-3-pool-value-does-not-consider-the-open-funding-fees-sherl.md -->
<!-- date: 2024-05 -->

## Key info

| | |
|---|---|
| **Protocol** | ELFI |
| **Finding** | Sherlock H-3, AuditVault 34765 |
| **Vulnerable code** | `LpPoolQueryProcess.getPoolIntValue` |
| **Harm** | Quoted share price is 1e18. Fair price is 2e18. A 1000 BASE deposit withdraws 1500 BASE. The fair withdrawal is 1000 BASE. |
| **Chain** | local synthetic |

## TL;DR

The pool holds 1000 BASE and is already owed 1000 BASE of open funding. `getPoolIntValue` sums `amount + unsettledAmount + unPnl` and leaves the open funding out, so the share price is 1e18 instead of 2e18. A deposit of 1000 BASE mints 1000 shares instead of 500. When the position update writes the funding into `unsettledAmount`, those shares redeem 1500 BASE. The fair redemption is 1000 BASE. The depositor's profit is 500 BASE, taken from the existing LPs. The control adds `openFundingFee` to the sum. The same deposit mints 500 shares and withdraws 1000 BASE.

## The vulnerable code

```solidity
if (pool.baseTokenBalance.amount > 0 || pool.baseTokenBalance.unsettledAmount > 0) {
    int256 unPnl = getMarketUnPnl(pool.symbol, oracles, true, pool.baseToken, true);
    int256 baseTokenPrice = OracleProcess.getIntOraclePrices(oracles, pool.baseToken, true);
    // @> VULN: openFundingFee is not in the sum, so the share price is 1e18 instead of 2e18
    value = tokenToUsdInt((amount + unsettledAmount + unPnl), 18, baseTokenPrice);
}
```

The report's expression is `(amount + unsettledAmount + unPnl)` converted to USD. Funding is only copied into `unsettledAmount` when a position is updated. Until then the share price is low, and after the update it jumps with no change in supply.

## Root cause

Open funding is a pool receivable that `getPoolIntValue` does not count. Mint and redeem both divide by that value. A depositor who arrives before the position update is given too many shares for the true value, then redeems them after the update at the spiked value.

## Preconditions

One pool, base price 1, no unsettled amount, no unrealised PnL. Cash is 1000 BASE. Open funding owed to the pool is 1000 BASE. Stake-token supply is 1000 shares, all held by an existing LP. The depositor has 1000 BASE. The position update that realizes the funding happens after the deposit and before the withdrawal. `run()` does not warp.

## Attack walkthrough

1. `sharePrice` calls `getPoolIntValue`. The sum is 1000. Quoted price is 1e18. Fair price is `(1000 + 1000) / 1000 = 2e18`.
2. Deposit 1000 BASE. Shares minted = `1000 * 1000 / 1000 = 1000`. Fair mint = `1000 * 1000 / 2000 = 500`.
3. The position update sets `unsettledAmount` to 1000 and delivers those tokens to the pool. Cash plus unsettled is now 3000. Supply is 2000.
4. Withdraw 1000 shares. Assets out = `1000 * 3000 / 2000 = 1500`.
5. Fair withdrawal of the 500 shares on a supply of 1500 is `500 * 3000 / 1500 = 1000`.

The control's `getPoolIntValue` adds `openFundingFee`. Price is 2e18, the deposit mints 500 shares, and the withdrawal returns 1000 BASE.

## Diagrams

```mermaid
flowchart TD
    A["Pool cash 1000 BASE, open funding 1000 BASE, supply 1000"] --> B["VULN: getPoolIntValue returns 1000"]
    B --> C["Quoted share price 1e18. Fair price is 2e18"]
    C --> D["Deposit 1000 BASE mints 1000 shares, not 500"]
    D --> E["Position update adds the funding to unsettledAmount"]
    E --> F["1000 shares redeem 1500 BASE. Fair redemption is 1000"]
```

## Impact

The depositor puts in 1000 BASE and takes out 1500 BASE. The extra 500 BASE is the existing LP's share of funding that was not in the price. The quoted share price was 1e18 and the fair price was 2e18. The same gap works in the other direction for a redeemer who exits before a funding payment the pool owes: the quoted value is too high and they take too much cash. This case is the receivable side, and the withdrawal is too high.

## Remediation

Add the net open funding fee, across open positions, to `getPoolIntValue` before shares are minted or redeemed. Do not wait for a position update to copy it into `unsettledAmount`.

## Fix

**Count the open funding fee in the pool value.** The sum in `getPoolIntValue` gains one term,
`openFundingFee`, so the value is `amount + unsettledAmount + unPnl + openFundingFee`. The two
comment lines around it are reworded. That is the only change: the storage layout, the interface,
`deposit`, `withdraw` and `realizeFunding` are as before.

```diff
         if (amount > 0 || unsettledAmount > 0) {
             int256 unPnl = getMarketUnPnl();
             int256 baseTokenPrice = oraclePrice();
-            // @> VULN: openFundingFee is not in the sum, so the share price is 1e18 instead of 2e18
-            value = tokenToUsdInt((amount + unsettledAmount + unPnl), 18, baseTokenPrice);
-            // FIX: value = tokenToUsdInt(amount + unsettledAmount + unPnl + openFundingFee, 18, baseTokenPrice);
+            // FIX: openFundingFee is owed to the pool, so it is part of the pool value (share price 2e18)
+            value = tokenToUsdInt((amount + unsettledAmount + unPnl + openFundingFee), 18, baseTokenPrice);
+            // Funding no longer enters the value only when realizeFunding() copies it into unsettledAmount.
         }
```

**Why it stops the exploit.** The attack needs a share price that leaves out the funding the
pool is already owed. With the fix the pool's 1000 BASE of cash and 1000 BASE of open funding
give a value of 2000 BASE, so the quoted price on 1000 shares is 2e18, not 1e18. The run's check
that it got the low price (`require(quotedPrice == 1e18)`) reverts with `quoted price` and
nothing moves: the exploit keeps its 1000 BASE, the pool keeps its cash and its 1000 BASE
receivable. Doing the same deposit, `realizeFunding` and withdraw by hand on the patched pool
mints 500 shares and returns exactly the 1000 BASE deposited. Realizing the funding moves it from
`openFundingFee` to `unsettledAmount`, so the value stays 2000 BASE and the share price stays 2e18.
There is no spike to capture.

**Provenance.** The Sherlock finding
([issue #33](https://github.com/sherlock-audit/2024-05-elfi-protocol-judging/issues/33))
recommends adding the market's net funding fee, across all positions, to the pool value. ELFI
disputed it ("the pool will bear the risk of timing differences in funding fee settlements") and
labelled it Won't Fix; no fix PR is linked, so there is no shipped fix to adopt. The patch follows
the recommendation. In this reduction `openFundingFee` stands for the net open funding, so the
term is added at the sum, as in the PoC's own control. The `if (amount > 0 || unsettledAmount > 0)`
guard is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/34765-h-3-pool-value-does-not-consider-the-open-funding-fees-sherl.sol](patch/src/test/34765-h-3-pool-value-does-not-consider-the-open-funding-fees-sherl.sol);
[test/34765-h-3-pool-value-does-not-consider-the-open-funding-fees-sherl_patch.sol](test/34765-h-3-pool-value-does-not-consider-the-open-funding-fees-sherl_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_withdrawal_is_high_because_price_ignored_funding` (control, original code) | PASS: quoted price 1e18, fair 2e18; 1000 BASE in, 1500 BASE out, 500 BASE taken from the LP |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: quoted price 2e18; `run()` reverts with `quoted price`; no shares minted, pool keeps 1000 BASE and the 1000 BASE of funding; the same sandwich by hand mints 500 shares and withdraws 1000 BASE |
| `test_patched_realizeFundingKeepsSharePrice` (functionality) | PASS: value 2000 BASE and price 2e18 before and after `realizeFunding`, funding counted once |
| `test_patched_depositWithdrawWithoutFunding` (functionality) | PASS: with no open funding, a 400 BASE deposit mints 400 shares and redeems 400 BASE, as before |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed pool. "Go to the fix" stops on the sum that now adds `openFundingFee`.

## How to reproduce

```bash
cd 34765-h-3-pool-value-does-not-consider-the-open-funding-fees-sherl_exp
forge test -vv
```

The forge log shows `quoted price: 1000000000000000000`, `fair price: 2000000000000000000`, `withdrawn: 1500000000000000000000`, `fair withdraw: 1000000000000000000000`. The control withdraws `1000000000000000000000`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/34765-h-3-pool-value-does-not-consider-the-open-funding-fees-sherl.md
- Sherlock judging: https://github.com/sherlock-audit/2024-05-elfi-protocol-judging/issues/33
- Reviewed tree: https://github.com/sherlock-audit/2024-05-elfi-protocol/blob/8a1a01804a7de7f73a04d794bf6b8104528681ad/elfi-perp-contracts/contracts/process/LpPoolQueryProcess.sol
