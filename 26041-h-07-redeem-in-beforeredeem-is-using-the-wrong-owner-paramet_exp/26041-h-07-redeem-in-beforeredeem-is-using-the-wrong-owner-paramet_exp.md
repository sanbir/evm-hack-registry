# Maia DAO — redeem() in beforeRedeem uses the wrong owner parameter

> **Vulnerability classes:** see taxonomy below

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/26041-h-07-redeem-in-beforeredeem-is-using-the-wrong-owner-paramet_exp.sol](test/26041-h-07-redeem-in-beforeredeem-is-using-the-wrong-owner-paramet_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/26041-h-07-redeem-in-beforeredeem-is-using-the-wrong-owner-paramet.md -->
<!-- date: 2023-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — beforeRedeem(receiver) accrues the wrong address; owner shares burned without accrue; 100 RWD stranded |
| **Protocol** | Maia DAO |
| **Finding** | Code4rena · reporter **bin2chen** |
| **Report** | [https://code4rena.com/reports/2023-05-maia](https://code4rena.com/reports/2023-05-maia) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/26041-h-07-redeem-in-beforeredeem-is-using-the-wrong-owner-paramet.md) |
| **Status** | Audit finding — reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident.

---

## TL;DR

1. redeem burns _owner shares but calls beforeRedeem(receiver).\n2. flywheel.accrue hits receiver (0 shares).\n3. Owner never accrues; rewards stranded in flywheel.

## Diagrams

```mermaid
flowchart TD
    A[Setup vulnerable state] --> B[Trigger vulnerable path]
    B --> C[Harm asserted in run]
```

## Impact

beforeRedeem(receiver) accrues the wrong address; owner shares burned without accrue; 100 RWD stranded

## Fix

**Accrue the owner whose shares redeem burns.** `redeem` calls `beforeRedeem` with `_owner` instead of `receiver`, so `flywheel.accrue` records that account's yield while the shares still exist. The storage layout and the five-argument `redeem` interface are unchanged. `redeemFixed`, the control helper, is left as it was.

```diff
         if (receiver == address(0)) revert("ReceiverIsZeroAddress");

         uint256 _tokenId = tokenId;
-        beforeRedeem(_tokenId, receiver); // @> VULN: accrues receiver, not _owner whose shares are burned
-        // FIX: beforeRedeem(_tokenId, _owner);
+        beforeRedeem(_tokenId, _owner); // accrue the owner whose shares are burned

         amount0 = sharesAmt;
         amount1 = 0;
```

**Why it stops the exploit.** The run still redeems 100 shares and pays the underlying to `0xBEEF`. Accrue now credits 100 RWD to the owner first, then the shares are burned. `flywheel.claim` pays that 100 RWD and the flywheel balance drops to 0, so `require(ownerClaimed == 0)` reverts with `owner lost rewards - never accrued before burn`. The redeem is rolled back: the owner still holds 100 shares, and a claim after the revert pays the 100 RWD.

**Provenance.** This is the argument [Maia shipped](https://github.com/Maia-DAO/eco-c4-contest/blob/577-57-504-658-583-730/src/talos/base/TalosBaseStrategy.sol) on the branch named in the sponsor comment on Code4rena issue 730, the same change the report recommends. [Maia-DAO/talos](https://github.com/Maia-DAO/talos/blob/main/src/base/TalosBaseStrategy.sol) `main` still calls `beforeRedeem(_tokenId, _owner)`; that `redeem` also takes a `deadline`, which this reduced contract does not, so the patch adopts only the owner argument.

**Verified with Foundry.** The patched copy is [patch/src/test/26041-h-07-redeem-in-beforeredeem-is-using-the-wrong-owner-paramet.sol](patch/src/test/26041-h-07-redeem-in-beforeredeem-is-using-the-wrong-owner-paramet.sol). [test/26041-h-07-redeem-in-beforeredeem-is-using-the-wrong-owner-paramet_patch.sol](test/26041-h-07-redeem-in-beforeredeem-is-using-the-wrong-owner-paramet_patch.sol) runs the same `Exploit` against it.

```bash
cd 26041-h-07-redeem-in-beforeredeem-is-using-the-wrong-owner-paramet_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_wrong_owner_param_strands_rewards` (control, original code) | PASS: owner claimed 0, 100 RWD stranded in the flywheel |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `owner lost rewards - never accrued before burn`; shares stay 100; a claim after the revert pays 100 RWD and the flywheel is empty |
| `test_patched_redeemToOtherReceiverPaysOwner` (functionality) | PASS: a full redeem to another receiver pays the owner 100 RWD and the receiver 100 underlying; a 40-share redeem pays the pending 100 RWD, and the remaining 60 shares later earn 60 RWD |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed strategy. "Go to the fix" stops on `beforeRedeem(_tokenId, _owner)`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/26041-h-07-redeem-in-beforeredeem-is-using-the-wrong-owner-paramet.md)
- [Code4rena report](https://code4rena.com/reports/2023-05-maia)
- Reduced synthetic: `test/26041-h-07-redeem-in-beforeredeem-is-using-the-wrong-owner-paramet.sol` (C2 local-deploy)
