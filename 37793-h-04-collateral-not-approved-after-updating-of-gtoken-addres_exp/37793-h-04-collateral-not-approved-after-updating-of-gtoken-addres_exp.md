# Gains Network: updateGToken never approves the new gToken

> **Vulnerability classes:** `vuln/logic/missing-allowance`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37793-h-04-collateral-not-approved-after-updating-of-gtoken-addres.md -->
<!-- date: 2024-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1,000 USDC stays in the diamond. The new gToken allowance is 0 and pull reverts |
| **Vulnerable contract** | `TradingStorage.updateGToken` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-02 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | gToken pointer is replaced without collateral.approve |

## TL;DR

`addCollateral` approves the gToken for `type(uint256).max`. `updateGToken` writes the new address into `gTokens[index]` and does not approve it. The new gToken's `transferFrom` of the 1,000 USDC sitting in the diamond reverts. The collateral cannot move.

## The vulnerable code

```solidity
gTokens[index] = _gToken; // @> VULN: new gToken stored, collateral.approve is never called
```

```diff
  gTokens[index] = _gToken;
+ collateral.approve(_gToken, type(uint256).max);
```

## Root cause

The allowance is granted only in `addCollateral`, to the address passed at that moment. Replacing the stored gToken does not move or extend that allowance. The old gToken remains approved. The new one has allowance 0.

## Preconditions

- The diamond holds `1000e6` collateral.
- `addCollateral` already approved the old gToken and the staking address.
- Governance calls `updateGToken` with a non-zero new gToken.

## Attack walkthrough

1. `updateGToken` passes the index and zero-address checks.
2. `gTokens[1]` becomes the new gToken. No `approve` runs.
3. The new gToken calls `pull` for `1000e6`.
4. `transferFrom` reverts on allowance.
5. The diamond still holds `1000e6` and the new gToken holds 0.
6. The control approves during `updateGToken` and the pull succeeds.

## Diagrams

```mermaid
flowchart TD
    A["addCollateral approves the original gToken"] --> B["updateGToken stores a new gToken"]
    B --> C["VULN no approve for the new address"]
    C --> D["pull calls transferFrom"]
    D --> E["Allowance is 0 and the call reverts"]
    E --> F["1000 USDC stays in the diamond"]
    B --> G["Control approves max for the new gToken"]
    G --> H["Control pull moves the 1000 USDC"]
```

## Impact

After a gToken rotation, the new vault cannot pull collateral out of the diamond. The 1,000 USDC in this run stays put. Users who depend on the new gToken to move that collateral cannot withdraw or settle through it.

## Fix

**Revoke the old gToken and approve the new one in updateGToken.** Before `gTokens[index]` is
overwritten, `updateGToken` sets the collateral allowance of the old gToken to 0 and approves the
new gToken for `type(uint256).max`. Nothing else changes: the storage layout, the interface and
`addCollateral` are as before. This is the fix Gains Network shipped
([verified `GNSTradingStorage` facet on Arbiscan](https://arbiscan.io/address/0xe1C452430B52d6B57B2D9BcCEB4B50d8794cdD18#code)).

```diff
         if (_gToken == address(0)) {
             revert("ZeroAddress");
         }
-        gTokens[index] = _gToken; // @> VULN: S2 new gToken stored, collateral.approve is never called
+        // FIX: revoke the old vault and approve the new one before storing it
+        MockToken(_collateral).approve(gTokens[index], 0);
+        MockToken(_collateral).approve(_gToken, type(uint256).max);
+        gTokens[index] = _gToken;
     }
```

**Why it stops the exploit.** The harm is that the rotated gToken has no allowance, so its `pull`
of the 1,000 USDC reverts and the collateral stays in the diamond. With the fix the new gToken is
approved during `updateGToken`, its `pull` moves all 1,000 USDC, and the run's check that the pull
reverted (`require(pullReverted)`) fails with `new gToken pulled`, so the run is rolled back. The
same steps outside the run leave the diamond at 0 and the new gToken at 1,000 USDC. The old gToken
loses its allowance and can no longer pull.

**Provenance.** Pashov recommended adding an `approve` call to `TradingStorageUtils.updateGToken`.
The report names a fixes-review commit in Gains Network's private contracts repository. The
shipped code is public: the `GNSTradingStorage` facet that was added to the Arbitrum
`GNSMultiCollatDiamond` (`0xFF162c694eAA571f685030649814282eA457f169`) on 2024-05-16 is verified,
and its `updateGToken` calls `collateral.approve(s.gTokens[index], 0)` and
`collateral.approve(_gToken, type(uint256).max)` before `s.gTokens[index] = _gToken`. The patch
applies both calls, so it also revokes the old gToken, which the recommendation does not ask for.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37793-h-04-collateral-not-approved-after-updating-of-gtoken-addres.sol](patch/src/test/37793-h-04-collateral-not-approved-after-updating-of-gtoken-addres.sol);
[test/37793-h-04-collateral-not-approved-after-updating-of-gtoken-addres_patch.sol](test/37793-h-04-collateral-not-approved-after-updating-of-gtoken-addres_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_new_gtoken_cannot_pull` (control, original code) | PASS: pull reverts, 1,000 USDC stuck in the diamond, new gToken allowance 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `new gToken pulled`; repeating the steps, the new gToken pulls 1,000 USDC and the diamond holds 0 |
| `test_patched_rotationMovesAllowance` (functionality) | PASS: `DoesntExist` and `ZeroAddress` still revert; after the rotation the old gToken's allowance is 0 and its pull reverts, the new gToken pulls the remaining 900 USDC, the staking allowance is untouched |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed `TradingStorage`. "Go to the fix" stops on the `approve` of the new
gToken inside `updateGToken`.

## How to reproduce

```bash
cd 37793-h-04-collateral-not-approved-after-updating-of-gtoken-addres_exp
forge test -vv
```

`output.txt` is the captured passing run. The control test checks the recommended fix.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/37793-h-04-collateral-not-approved-after-updating-of-gtoken-addres.md
- Report: https://github.com/pashov/audits/blob/master/team/md/GainsNetwork-security-review-February.md
- Provenance: Pashov Gains Network February review, TradingStorageUtils.updateGToken. The blamed function is quoted in the finding.
