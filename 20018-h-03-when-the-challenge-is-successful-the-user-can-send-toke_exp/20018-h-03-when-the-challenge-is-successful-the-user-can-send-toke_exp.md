# Frankencoin — Successful challenge + collateral top-up skips cooldown

> **Vulnerability classes:** vuln/wrong-condition · vuln/direct-drain · vuln/frontrun-exposure

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/20018-h-03-when-the-challenge-is-successful-the-user-can-send-toke.sol](test/20018-h-03-when-the-challenge-is-successful-the-user-can-send-toke.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/20018-h-03-when-the-challenge-is-successful-the-user-can-send-toke.md -->
<!-- date: 2023-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — after a successful challenge, the position owner front-runs with a collateral top-up so `cooldown` is not extended to `expiration`, then mints at the inflated liquidation price the challenge was meant to lock out |
| **Protocol** | [Frankencoin](https://frankencoin.com) — collateralized ZCHF stablecoin with auction-based challenges |
| **Vulnerable code** | `Position.internalWithdrawCollateral` — only sets `cooldown = expiration` when post-withdraw balance is below `minimumCollateral` |
| **Bug class** | Conditional cooldown gate skipped via front-run deposit |
| **Finding** | Code4rena — Frankencoin, 2023-04 · #20018 · reporter **cccz** |
| **Report** | [code4rena.com/reports/2023-04-frankencoin](https://code4rena.com/reports/2023-04-frankencoin) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/20018-h-03-when-the-challenge-is-successful-the-user-can-send-toke.md) |
| **Status** | Audit finding — confirmed by Frankencoin (*"Excellent finding! Will implement 1 day cooldown on successful challenges."*) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. On a successful challenge, `internalWithdrawCollateral` only extends `cooldown` when remaining collateral is below `minimumCollateral`.
2. The owner MEV-front-runs `end()` by transferring matching collateral into the position.
3. After withdraw, balance is still ≥ minimum → cooldown is **not** extended.
4. Owner immediately mints at the inflated price the challenge was supposed to lock out.

## The vulnerable code

```solidity
function internalWithdrawCollateral(address target, uint256 amount) internal returns (uint256) {
    IERC20(collateral).transfer(target, amount);
    uint256 balance = collateralBalance();
    // @> VULN: cooldown only extended when balance < minimumCollateral
    if (balance < minimumCollateral) {
        cooldown = expiration;
    }
    return balance;
}
```

**Fix:** always extend cooldown on a successful challenge (e.g. 1 day), not only when balance drops below minimum.

## Root cause

The cooldown extension is gated on the **post-withdraw balance** rather than on the fact that a challenge succeeded. Any external ERC20 transfer into the position before `end()` can keep the balance above the threshold and silently disable the intended minting freeze.

## Attack walkthrough

1. Position holds exactly `minimumCollateral` at an inflated `price`.
2. Challenge covers full collateral; period already elapsed.
3. Owner donates `minimumCollateral` into the position (front-run).
4. `end()` withdraws one unit; one unit remains → `if (balance < minimum)` is false.
5. Owner mints `price` ZCHF against the remaining collateral.

## Diagrams

```mermaid
sequenceDiagram
  participant Owner
  participant Position
  participant Hub as MintingHub
  Owner->>Position: donateCollateral (front-run top-up)
  Hub->>Position: notifyChallengeSucceeded / internalWithdrawCollateral
  Note over Position: balance still >= minimum
  Note over Position: cooldown NOT set to expiration
  Owner->>Position: mint(inflated amount)
  Note over Owner: under-backed ZCHF created
```

## Impact

A successful challenge no longer freezes minting. The owner can mint large ZCHF against residual minimum collateral at the pre-challenge inflated price — direct under-collateralized debt creation.

## Taxonomy

- genome: wrong-condition, direct-drain, frontrun-exposure
- sector: lending
- severity: high
- platform: code4rena

## Fix

**Restrict minting for 3 days after every successful challenge.** `notifyChallengeSucceeded` calls `_restrictMinting(3 days)` before it withdraws collateral. The helper sets `cooldown` to `block.timestamp + 3 days` when that horizon is later than the current cooldown. Storage layout and the external interface stay the same. `internalWithdrawCollateral` still sets `cooldown` to `expiration` when the balance left behind is below `minimumCollateral`. This is the fix Frankencoin shipped in [`PositionV1`](https://github.com/Frankencoin-ZCHF/Frankencoin/blob/cdb416aca79a5b04b574d9b6872942fbab664a99/contracts/minting/v1/PositionV1.sol#L452-L454).

```diff
         return balance;
     }
+
+    function _restrictMinting(uint256 period) internal {
+        uint256 horizon = block.timestamp + period;
+        if (horizon > cooldown) {
+            cooldown = horizon;
+        }
+    }

         minted -= repayment;
+        // Give time for additional challenges before the owner can mint again. In particular,
+        // the owner might have added collateral only seconds before the challenge ended, preventing a close.
+        _restrictMinting(3 days);
         internalWithdrawCollateral(_bidder, _size);
```

**Why it stops the exploit.** The owner still donates 1 WETH (`1e18`) before `end()`, and the payout still leaves 1 WETH, so `balance < minimumCollateral` is false. `_restrictMinting` has stored a cooldown 3 days ahead. `Exploit.run` then hits `require(block.timestamp >= cooldownAfterChallenge, "still cooling")` and reverts, before `position.mint`. The 1000 ZCHF (`1000e18`) is not created. After the revert the exploit's ZCHF balance is 0, `position.minted()` is 0, and the position still holds its original 1 WETH.

**Provenance.** Shipped `PositionV1.notifyChallengeSucceeded` calls `_restrictMinting(3 days)` immediately before the collateral payout ([L452–L454](https://github.com/Frankencoin-ZCHF/Frankencoin/blob/cdb416aca79a5b04b574d9b6872942fbab664a99/contracts/minting/v1/PositionV1.sol#L452-L454); helper [L315–L320](https://github.com/Frankencoin-ZCHF/Frankencoin/blob/cdb416aca79a5b04b574d9b6872942fbab664a99/contracts/minting/v1/PositionV1.sol#L315-L320)). The comment on that call is the one in the diff: the owner might have added collateral seconds before the challenge ended. On [Code4rena issue 691](https://github.com/code-423n4/2023-04-frankencoin-findings/issues/691#issuecomment-1528913130) luziusmeisser wrote that Frankencoin would implement a 1 day cooldown. The deployed helper uses 3 days, the same period as a liquidation-price increase. The "1 day" note in the vulnerable snippet above is that contest comment. This reduction had no `_restrictMinting`, so the function is copied in. A horizon earlier than the current cooldown leaves that cooldown in place, so a full withdrawal's `expiration` freeze stays.

**Verified with Foundry.** The patched copy is [patch/src/test/20018-h-03-when-the-challenge-is-successful-the-user-can-send-toke.sol](patch/src/test/20018-h-03-when-the-challenge-is-successful-the-user-can-send-toke.sol). [test/20018-h-03-when-the-challenge-is-successful-the-user-can-send-toke_patch.sol](test/20018-h-03-when-the-challenge-is-successful-the-user-can-send-toke_patch.sol) runs the same `Exploit` against it.

```bash
cd 20018-h-03-when-the-challenge-is-successful-the-user-can-send-toke_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_frontRun_topUp_skips_cooldown_and_mints` (control, original code) | PASS: the owner mints 1000 ZCHF and cooldown is not `expiration` |
| `test_noTopUp_extends_cooldown_blocks_mint` (control, original code) | PASS: balance is 0, cooldown equals `expiration`, and a later mint reverts with `cooldown` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `still cooling`; ZCHF balance 0, `minted` 0, collateral still 1 WETH |
| `test_patched_mintWorksAndChallengeCoolsForThreeDays` (functionality) | PASS: an open position mints 1000 ZCHF; a full withdrawal sets cooldown to 315360001 (`expiration`); a topped-up challenge sets cooldown to 259201 (settlement time + 3 days), mint reverts until that time, then mints 1000 ZCHF |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on `cooldown = horizon`, which stores `block.timestamp + 3 days`.

## Sources

- [AuditVault finding #20018](https://github.com/Auditware/AuditVault/blob/main/findings/20018-h-03-when-the-challenge-is-successful-the-user-can-send-toke.md)
- [Code4rena report 2023-04-frankencoin](https://code4rena.com/reports/2023-04-frankencoin)
- Reduced from [code-423n4/2023-04-frankencoin@1022cb1](https://github.com/code-423n4/2023-04-frankencoin/blob/1022cb106919fba963a89205d3b90bf62543f68f/contracts/Position.sol#L268-L276) (`Position.internalWithdrawCollateral`)
