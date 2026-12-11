# Pear — a withdrawal closes the position and it loses 50 collateral

> **Vulnerability classes:** vuln/logic/liquidation-logic · vuln/logic/state-update

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/65287-h-01-forced-premature-position-liquidation-through-withdrawa_exp.sol](test/65287-h-01-forced-premature-position-liquidation-through-withdrawa_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65287-h-01-forced-premature-position-liquidation-through-withdrawa.md -->
<!-- date: 2025-11 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the position of **200** is closed and loses **50** collateral so a **100 ASSET** withdrawal can be paid |
| **Protocol** | Pear vault |
| **Vulnerable code** | `requestWithdrawal` closes the position when the share value exceeds liquid cash |
| **Bug class** | Withdrawal forces a liquidation |
| **Finding** | Shieldify — Pear vault, November 2025 · id 65287, H-01 |
| **Report** | [Pear vault review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Pear-Vault-Security-Review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/65287-h-01-forced-premature-position-liquidation-through-withdrawa.md) |
| **Status** | Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

Liquid cash is **50 ASSET**. The position holds **200** of collateral. The caller has **400** of **1,000** shares, worth **100 ASSET**. That is more than the cash on hand, so `requestWithdrawal` closes the position at 75 percent. The close returns **150** and the position loses **N = 50**. The caller is paid **100 ASSET**. The position is 0.

Control pays only the liquid **50 ASSET**. The position stays **200**. `loss` stays **0**.

## The vulnerable code

```solidity
if (assets > liquid) {
    uint256 received = position * 75 / 100;
    // @> VULN: the withdrawal closes the position and the haircut is lost collateral
    loss = position - received;
    position = 0;
    liquid += received;
}
```

The fix pays `min(assets, liquid)` and does not write `position` or `loss`.

## Root cause

The queue checks that the caller has the shares. It does not check that the asset value of those shares fits in liquid cash. A withdrawal larger than cash forces the position closed, including at a loss.

## Preconditions

- Liquid cash is 50 ASSET. Position collateral is 200. Total shares are 1,000.
- The caller holds 400 shares and requests all of them.

## Attack walkthrough

1. The share value is `400 * 250 / 1000 = 100` ASSET. That is greater than 50 liquid.
2. The position is sold for 150. `loss` is 50. `position` becomes 0.
3. The vault pays the caller 100 ASSET.

Control transfers 50 ASSET and stops. The position is still 200.

## Diagrams

```mermaid
flowchart TD
  A["400 shares are worth 100 ASSET and liquid cash is 50"] --> B["requestWithdrawal closes the 200 position"]
  B --> C["The close returns 150"]
  C --> D["The position loses 50 collateral"]
  D --> E["The caller is paid 100 ASSET and the position is 0"]
```

## Impact

The position loses **50** collateral that a cash-only withdrawal would have left in place. Remaining depositors eat that haircut. The caller is paid **100 ASSET**.

## Remediation

Cap a withdrawal at liquid cash. Do not close the position inside `requestWithdrawal`.

## Fix

**Reject a withdrawal that does not fit in liquid cash instead of closing the position.**
`requestWithdrawal` now requires the asset value of the shares to be at most `liquid`; the branch
that sold the position to raise the difference is removed. That is the only change: the storage
layout (including `loss`, now never written) and the interface are as before.

```diff
     function requestWithdrawal(uint256 shares) external {
         require(balanceOf[msg.sender] >= shares, "shares");
         uint256 assets = shares * (liquid + position) / totalShares;
-        if (assets > liquid) {
-            uint256 received = position * 75 / 100;
-            // @> VULN: the withdrawal closes the position and the haircut is lost collateral
-            loss = position - received;
-            position = 0;
-            liquid += received;
-            asset.mint(address(this), received);
-        }
+        // FIX: a withdrawal must fit in liquid cash; it never closes the position
+        require(assets <= liquid, "liquidity");
         uint256 pay = assets;
         liquid -= pay;
         asset.transfer(msg.sender, pay);
```

**Why it stops the exploit.** The 400 shares are worth 100 ASSET and the vault holds 50 liquid.
On the original code that gap made `requestWithdrawal` sell the 200 position for 150 and book a
loss of 50. With the fix the request reverts with `liquidity`, the run is rolled back, the
position stays 200, `loss` stays 0 and the withdrawer is paid nothing. A request worth at most the
liquid cash (200 shares = 50 ASSET) is paid in full at the fair share value.

**Provenance.** Shieldify's H-01 ([report](https://github.com/shieldify-security/audits-portfolio-md/blob/main/PearProtocol-Vault-Security-Review.md))
says `requestWithdrawal` checks the share count but not whether the asset value of the shares
fits the vault's liquid capital, and marks the issue Fixed (fix review commit `5d154f0` of
`pear-protocol/pear-vault-smartcontracts`, a repository that is not public, so the shipped code
could not be read). The report's one-line recommendation, "only allow them to request withdrawal
for their shares", is aimed at repeated requests over the same shares; this one-call synthetic
does not model a queue, and here the caller does own the 400 shares. The patch therefore enforces
the check the finding's description names as missing, which is also what the same report's M-01
recommends (a balance sufficiency check in `requestWithdrawal`). The fix is ours. The PoC's
`PearVaultFixed` control caps the payout at liquid cash but still burns all 400 shares, so the
caller would receive 50 ASSET for shares worth 100; the patch rejects the request instead, so the
caller keeps their shares.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65287-h-01-forced-premature-position-liquidation-through-withdrawa.sol](patch/src/test/65287-h-01-forced-premature-position-liquidation-through-withdrawa.sol);
[test/65287-h-01-forced-premature-position-liquidation-through-withdrawa_patch.sol](test/65287-h-01-forced-premature-position-liquidation-through-withdrawa_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_withdraw_liquidates_the_position` (control, original code) | PASS: position 200 closed to 0, `loss` 50, withdrawer paid 100 ASSET |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `liquidity`; position 200, `loss` 0, withdrawer paid 0; the same 400-share request reverts on its own and the caller keeps the shares |
| `test_patched_withdrawalWithinLiquidityIsPaid` (functionality) | PASS: 200 shares pay 50 ASSET and 100 shares pay 25 ASSET with the position untouched; requesting more shares than held still reverts with `shares` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops on the `require` that now rejects the
100 ASSET withdrawal.

## Sources

- [AuditVault finding 65287](https://github.com/Auditware/AuditVault/blob/main/findings/65287-h-01-forced-premature-position-liquidation-through-withdrawa.md)
- [Shieldify Pear vault review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Pear-Vault-Security-Review.md)

### Taxonomy

- `severity/high`
- `sector/lending`
- `platform/shieldify`
