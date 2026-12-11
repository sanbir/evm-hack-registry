# Strata — a yield-phase redemption takes the vault's entire sUSDe balance

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57015-an-attacker-can-drain-the-entire-protocol-balance-of-susde-d.md -->
<!-- date: 2025-06 -->

## Key info

| | |
|---|---|
| **Protocol** | Strata |
| **Finding** | Cyfrin (Dacian), AuditVault 57015 |
| **Vulnerable code** | `pUSDe` yield-phase `_withdraw` |
| **Harm** | The yUSDe redeemer receives all 10 sUSDe the vault held |
| **Chain** | local synthetic |

## TL;DR

After the yield phase, a yUSDe redemption is supposed to turn yUSDe into pUSDe into sUSDe and to pay the caller's principal plus that caller's sUSDe yield. `previewYield` is added into `assets`, and the same `assets` is both the amount passed to `sUSDe.previewWithdraw` and the amount subtracted from `depositedBase`. The base falls by principal plus yield. The next redemption treats the missing base as more yield. Five 1-share redemptions, after a 5 USDe donation and with one other depositor of 5, transfer all 10 sUSDe to the caller. The vault is left at 0. The fixed path subtracts only principal: the caller receives 7 and the vault keeps 3.

## The vulnerable code

```solidity
if (PreDepositPhase.YieldPhase == currentPhase()) {
    // @> VULN: yield is added into assets, and depositedBase is later decreased by that sum.
    assets += previewYield(caller, shares);
    uint256 sUSDeAssets = susde.previewWithdraw(assets);
    _settle(caller, receiver, owner, assets, sUSDeAssets, shares);
}

// inside _settle
depositedBase -= baseAssets;
susde.transfer(receiver, tokenAssets);
```

`previewYield` is the report's formula: `total_USDe - min(total_USDe, depositedBase)`, times the caller's yUSDe shares over yUSDe's pUSDe balance. `previewWithdraw` rounds up, which is the same direction the report flags.

```diff
- assets += previewYield(caller, shares);
- uint256 sUSDeAssets = susde.previewWithdraw(assets);
- _settle(..., assets, sUSDeAssets, shares);
+ uint256 assetsPlusYield = assets + previewYield(caller, shares);
+ uint256 sUSDeAssets = susde.previewWithdraw(assetsPlusYield);
+ _settle(..., assets, sUSDeAssets, shares);
```

## Root cause

Yield is a claim on sUSDe that sits above `depositedBase`. It has to be included when choosing how much sUSDe to transfer. It must not be included in the number subtracted from `depositedBase`, because that base is the principal still owed to pUSDe depositors. Subtracting it makes the next `previewYield` count principal as yield. Repeating the redemption walks the base to zero and the sUSDe balance out to the yUSDe caller.

## Preconditions

The vault is in the yield phase. sUSDe has yield, here from donating 5 USDe into sUSDe in the same transaction. The report's PoC does the same with `USDe.mint(address(sUSDe), ...)`. No block delay is required. One depositor's pUSDe has been moved into yUSDe. Another depositor's pUSDe has not.

## Attack walkthrough

1. A depositor mints 5 pUSDe. The vault holds 5 sUSDe and `depositedBase` is 5.
2. The attacker mints 5 more. The vault holds 10 sUSDe and `depositedBase` is 10.
3. The attacker moves those 5 pUSDe into yUSDe.
4. The yield phase starts. 5 USDe is donated into sUSDe. `previewRedeem` of the 10 shares is 15, so yield is 5.
5. yUSDe redeems 1 share, five times. Each pass adds `previewYield` into `assets`, transfers `previewWithdraw` of that sum, and subtracts the sum from `depositedBase`.
6. The attacker holds 10 sUSDe. The vault holds 0. `depositedBase` is 0.

The control uses the diff above on the same deposits and the same donation. The caller receives 7 sUSDe. The vault keeps 3. `depositedBase` ends at 5, the other depositor's principal.

## Diagrams

```mermaid
flowchart TD
    A["Vault holds 10 sUSDe and yield of 5"] --> B["yUSDe redeems 1 share five times"]
    B --> C["VULN: assets plus yield is subtracted from depositedBase"]
    C --> D["Each slice transfers more sUSDe than principal"]
    D --> E["Attacker receives all 10 sUSDe"]
    E --> F["Fixed path pays 7 and leaves 3 in the vault"]
```

## Impact

The yUSDe caller receives the protocol's entire sUSDe balance, 10 shares, including the sUSDe that backs the other pUSDe depositor. That depositor's claim is 0. The fixed accounting pays the caller 7, which is their principal plus the yield this slice schedule assigns them, and leaves 3 shares in the vault.

## Remediation

Keep the yield inside the amount passed to `previewWithdraw`. Pass only the base assets, without yield, to the `depositedBase` subtraction.

## Fix

**Keep the yield out of the amount subtracted from depositedBase.** In the yield-phase branch
of `_redeemYield`, `previewYield` now goes into its own `yield` variable. The sUSDe sent is
still `previewWithdraw(assets + yield)`, but `assets`, the principal, is what `_settle`
subtracts from `depositedBase`. No storage, interface or other function changes. This is the
fix Strata shipped ([commit 903d052](https://github.com/Strata-Money/contracts/commit/903d0528eedf784a34a393bd9210adb28451b27c)).

```diff
         if (PreDepositPhase.YieldPhase == currentPhase()) {
-            // @> VULN: yield is added into assets, and depositedBase is later decreased by that sum.
-            assets += previewYield(caller, shares);
-            uint256 sUSDeAssets = susde.previewWithdraw(assets);
+            // @> FIX: yield is kept out of assets, so depositedBase falls only by the principal.
+            uint256 yield = previewYield(caller, shares);
+            uint256 sUSDeAssets = susde.previewWithdraw(assets + yield);
             _settle(caller, receiver, owner, assets, sUSDeAssets, shares);
         }
```

The comment above `depositedBase -= baseAssets;` in `_settle` is updated to match; that line
itself is unchanged.

**Why it stops the exploit.** The drain needs each redemption to cut `depositedBase` by more
than the principal redeemed, so that the next `previewYield` counts the other depositor's
principal as yield. With the fix each 1-share redemption cuts the base by exactly 1. The five
redemptions pay 2 + 1 + 1 + 2 + 1 = 7 sUSDe, the vault keeps 3 and `depositedBase` ends at 5,
the other depositor's principal. The exploit's check that it took all 10 sUSDe fails with
`attacker did not take all sUSDe` and the run is rolled back.

**Provenance.** Strata's commit computes `yield` separately, sizes the transfer with
`sUSDe.previewWithdraw(assets + yield)` and passes `assets` as the base to
`MetaVault._withdraw`. It also adds a `baseAssetsYield` parameter to `MetaVault._withdraw` that
only feeds the `Withdraw` event; this PoC's `_settle` emits no events, so that part is not
ported. Cyfrin's recommendation (an `assetsPlusYield` variable) is the same accounting change.
The fix does not touch the round-up in `previewWithdraw`, which the report flags separately in
its `@audit` comment. With this PoC's 0-decimal sUSDe every pass rounds up to a whole share, so
the redeemer's 7 sUSDe (10.5 USDe) is a little more than the 10 USDe of principal and yield it
is owed, and the 3 sUSDe left back the other depositor's 5 principal with 4.5 USDe. The
round-up is at most one unit of sUSDe per redemption, which is dust at sUSDe's real 18 decimals.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57015-an-attacker-can-drain-the-entire-protocol-balance-of-susde-d.sol](patch/src/test/57015-an-attacker-can-drain-the-entire-protocol-balance-of-susde-d.sol);
[test/57015-an-attacker-can-drain-the-entire-protocol-balance-of-susde-d_patch.sol](test/57015-an-attacker-can-drain-the-entire-protocol-balance-of-susde-d_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_takes_the_whole_susde_balance` (control, original code) | PASS: the redeemer holds all 10 sUSDe, the vault 0, `depositedBase` 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `attacker did not take all sUSDe`; the same steps without that check pay 7 sUSDe, the vault keeps 3, `depositedBase` 5 |
| `test_patched_yieldAndPrincipalRedeemCorrectly` (vault still works) | PASS: a yUSDe holder redeems 10 principal + 20 yield for 15 sUSDe (30 USDe), then the other depositor redeems 10 pUSDe for 5 sUSDe (10 USDe); vault and `depositedBase` end at 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the first redemption's
`previewWithdraw(assets + yield)`, where the yield sizes the transfer without entering `assets`.

## How to reproduce

```bash
cd 57015-an-attacker-can-drain-the-entire-protocol-balance-of-susde-d_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/57015-an-attacker-can-drain-the-entire-protocol-balance-of-susde-d.md
- Cyfrin report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-06-11-cyfrin-strata-v2.1.md
- Fix commit cited by the report: https://github.com/Strata-Money/contracts/commit/903d0528eedf784a34a393bd9210adb28451b27c
