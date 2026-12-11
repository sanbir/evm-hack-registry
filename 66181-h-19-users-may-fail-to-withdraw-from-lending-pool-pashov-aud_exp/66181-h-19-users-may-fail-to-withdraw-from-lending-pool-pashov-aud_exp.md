# Regnum Aurum: yield skim leaves the RToken 10 short of a withdrawal

> **Vulnerability classes:** `vuln/logic/fee-calculation` · `vuln/dos/frozen-funds`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66181-h-19-users-may-fail-to-withdraw-from-lending-pool-pashov-aud.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Lender's withdrawal of 100 crvUSD reverts. 10 is diverted to unclaimed rewards |
| **Vulnerable contract** | `LendingPool.withdrawFromVault` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | required vault withdrawal ignores the yield debit |

## TL;DR

`ensureLiquidity` withdraws `amount - rTokenBalance` from the curve vault. `withdrawFromVault` then skims yield from that same amount before forwarding crvUSD. With 40 already in the RToken and a share price of 1.2 against a stored 1.0, a 60 withdrawal burns 50 shares and books 10 of yield. The RToken receives 50, holds 90, and cannot pay 100. The lender receives nothing.

## The vulnerable code

```solidity
yield = (burnedShares * priceDiff) / 1 ether;
unclaimedRewards += yield; // @> VULN: yield is taken out of the assets just withdrawn for the lender
uint256 transferAmount = amount - yield;
token.transfer(address(rtoken), transferAmount);
```

The report says `requiredAmount` has to be grossed up by the yield that will be removed.

## Root cause

The shortfall is computed from the RToken balance alone. The very next function reduces the assets that arrive by the yield. Those two steps are not the same number, so the RToken is short by exactly the yield.

## Preconditions

- RToken holds 40 crvUSD. The lender wants 100.
- Curve vault holds 60 and `pricePerShare` is 1.2 ether.
- `lastSharePrice` is 1 ether, so the price gap is 0.2.

## Attack walkthrough

1. Mint 40 to the RToken and 60 to the curve vault.
2. `ensureLiquidity(100)` computes a 60 shortfall and withdraws it.
3. Burned shares are 60 / 1.2 = 50. Yield is 50 * 0.2 = 10.
4. 50 is forwarded. RToken balance is 90. Pool keeps 10 as `unclaimedRewards`.
5. `RToken.pay(lender, 100)` reverts. Lender balance stays 0.

## Diagrams

```mermaid
flowchart TD
    A["RToken has 40 and the lender wants 100"] --> B["ensureLiquidity withdraws the 60 shortfall"]
    B --> C["Share price 1.2 burns 50 shares"]
    C --> D["VULN 10 of yield is added to unclaimedRewards"]
    D --> E["Only 50 reaches the RToken"]
    E --> F["Pay of 100 reverts and the lender receives 0"]
```

## Impact

The lender cannot withdraw. Ten crvUSD that was pulled to cover them is now protocol yield. At a flat share price the same 60 would arrive intact and 40 + 60 would pay the withdrawal.

## Remediation

When sizing `withdrawFromVaultAmount`, divide by the fraction that will remain after the yield skim, or forward `amount` and account yield from a surplus instead of from the lender's proceeds.

## Fix

**Forward the full vault withdrawal to the RToken instead of skimming yield from it.**
`withdrawFromVault` transfers all of `amount` to the RToken and no longer books share-price
yield out of it. `ensureLiquidity` is unchanged: it still withdraws exactly the RToken's
shortfall, which now arrives in full. The storage layout and the interface are unchanged
(`lastSharePrice` and `unclaimedRewards` stay where they are).

```diff
     function withdrawFromVault(uint256 amount) internal {
-        uint256 currentSharePrice = vault.pricePerShare(true);
-        uint256 burnedShares = vault.withdraw(amount, address(this), address(this));
-
-        uint256 yield;
-        if (currentSharePrice > lastSharePrice) {
-            uint256 priceDiff = currentSharePrice - lastSharePrice;
-            yield = (burnedShares * priceDiff) / 1 ether; // @> VULN: yield is taken out of the assets just withdrawn for the lender
-            unclaimedRewards += yield;
-        } else {
-            yield = 0;
-        }
-        uint256 transferAmount = amount - yield;
-        token.transfer(address(rtoken), transferAmount);
+        // FIX: no yield is skimmed out of a withdrawal. Yield stays in the vault as surplus over
+        // principal (lastSharePrice is untouched) and is harvested from there, not from the lender.
+        vault.withdraw(amount, address(this), address(this));
+        token.transfer(address(rtoken), amount); // FIX: the RToken receives everything withdrawn for it
     }
```

**Why it stops the exploit.** The withdrawal fails because the 60 pulled from the curve vault
reaches the RToken as 50: 10 of it (50 burned shares times the 0.2 price gap) is kept as
`unclaimedRewards`. With the fix all 60 is forwarded, the RToken holds 40 + 60 = 100 and
`pay(LENDER, 100)` succeeds. The run's own check that the withdrawal failed then reverts with
`withdrawal paid`. Replaying the same state and calls outside that check, the lender receives
100 crvUSD, `unclaimedRewards` is 0 and the pool holds nothing.

**Provenance.** Pashov's recommendation is to make `requiredAmount` in `ensureLiquidity` allow
for the yield that `withdrawFromVault` deducts, that is, to withdraw more than the shortfall.
The 2025-05-06 report is no longer in `pashov/audits`, and Regnum Aurum's contracts repository
is private, so no fix commit could be checked. The gross-up alone does not help when the vault
position cannot supply the extra amount. Here the vault holds 60 and the gross-up would ask for
72. In the audited code the `maxWithdrawable` cap would clamp the request back down and leave
the same shortfall. The patch removes the cause instead: yield is never taken out of a lender's
withdrawal. This is the second option in the Remediation section above. It also matches Regnum
Aurum's later code as quoted in the
[2025-08-12 Pashov review](https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-08-12.md),
where `withdrawFromVault` records vault yield as `pendingRewards` and `_harvestYield` collects
it separately.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66181-h-19-users-may-fail-to-withdraw-from-lending-pool-pashov-aud.sol](patch/src/test/66181-h-19-users-may-fail-to-withdraw-from-lending-pool-pashov-aud.sol);
[test/66181-h-19-users-may-fail-to-withdraw-from-lending-pool-pashov-aud_patch.sol](test/66181-h-19-users-may-fail-to-withdraw-from-lending-pool-pashov-aud_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_skim_makes_rtoken_short` (control, original code) | PASS: withdrawal fails, lender 0, RToken 90, 10 skimmed into the pool |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `withdrawal paid`; replaying the same calls pays the lender 100 crvUSD, `unclaimedRewards` 0, pool empty |
| `test_patched_ensureLiquidityPaysShortfallAndLeavesSurplus` (functionality) | PASS: with 72 in the vault the RToken is topped up to 100 and 12 stays in the vault; at a flat share price a 30 withdrawal pulls the 20 shortfall and is paid |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed pool. "Go to the fix" stops on the transfer that now forwards all 60
to the RToken.

## How to reproduce

```bash
cd 66181-h-19-users-may-fail-to-withdraw-from-lending-pool-pashov-aud_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66181-h-19-users-may-fail-to-withdraw-from-lending-pool-pashov-aud.md
- Pashov review: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
