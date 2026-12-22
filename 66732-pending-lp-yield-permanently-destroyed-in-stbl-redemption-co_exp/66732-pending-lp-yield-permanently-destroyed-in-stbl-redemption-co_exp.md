# A new STBL deposit burns the pool NFT and destroys 100 of pending LP yield

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66732-pending-lp-yield-permanently-destroyed-in-stbl-redemption-co.md -->
<!-- date: 2026-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 YLD stranded on a burned pool NFT. The existing LP harvests 0 |
| **Vulnerable contract** | `STBL_Redemption_Core.iDeposit` |
| **Attacker EOA** | `0x0000000000000000000000000000000000066732` (any new depositor) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2026-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Deposit merges and burns the pool NFT before `iClaimYield` |

## TL;DR

`iDeposit` snapshots the new depositor at the current `rewardIndex` and then `spliter.merge` burns the pool NFT. It never calls `iClaimYield`. `disableYield` parks the pending yield on the burned id, and `claim` on that id reverts. One new deposit of 1,000 shares destroys 100 YLD that the existing LP had already accrued. Calling `iClaimYield` before the merge pays that LP the full 100.

## Background

Cyfrin's June 2026 STBL Ess review. The redemption pool holds one YLD NFT for every LP. Yield accrues on that id inside `YieldDistributor` and reaches LPs only when `iClaimYield` pulls it into `rewardIndex`. A later deposit is supposed to flush that yield first. It does not.

## The vulnerable code

```solidity
function iDeposit(uint256 _id) internal {
    _updateRewards(msg.sender); // snapshot at stale rewardIndex
    // @> VULN: iDeposit never calls iClaimYield, so merge burns the pool NFT and strands its pending yield
    NFTID = spliter.merge(NFTID, _id); // burns old NFTID
    userData[msg.sender].stableValueNet += MetaData.stableValueNet;
    totalSupply += MetaData.stableValueNet;
}
```

`merge` calls `disableYield` on the old id. That copies `pending` into `earned` and clears `alive`. The next `claim` reverts because the NFT is gone. The merged NFT starts at zero pending yield, so a later `iClaimYield` returns 0.

## Root cause

The pool's accounting only pays yield that has been copied into `rewardIndex`. Burning the NFT before that copy leaves the tokens in the distributor under an id nobody can claim.

## Preconditions

- One LP already has 1,000 shares on NFT id 1.
- 100 YLD has accrued on that id and has not been claimed.
- Anyone can call `deposit` with a new NFT. No role is required.

## Attack walkthrough

1. The distributor mints 100 YLD of pending yield for NFT 1.
2. A new depositor calls `deposit` for 1,000 shares.
3. `iDeposit` snapshots them at `rewardIndex` 0, then merge burns NFT 1.
4. `disableYield` stores the 100 YLD on the dead id.
5. The existing LP harvests 0. `iClaimYield` on the new NFT also returns 0.
6. The control claims before the merge. The same LP receives 100 YLD and the distributor is empty.

## Diagrams

```mermaid
flowchart TD
    A["Pool NFT 1 has 100 YLD pending for the existing LP"] --> B["A new depositor calls deposit"]
    B --> C["VULN: iDeposit merges and burns NFT 1 before iClaimYield"]
    C --> D["disableYield stores the 100 YLD on the burned id"]
    D --> E["The existing LP harvests 0 and the tokens stay in the distributor"]
    B --> F["Control calls iClaimYield before the merge"]
    F --> G["Control pays the existing LP the full 100 YLD"]
```

## Impact

The distributor still holds 100 YLD. The existing LP's harvest pays 0, and `claim` on the burned id reverts. That yield cannot be redirected to the new depositor either, because their snapshot is the pre-claim index. The control path pays the existing LP the full 100 YLD.

## Remediation

Call `iClaimYield` at the start of `iDeposit` when `totalSupply > 0`, before `_updateRewards` and before `merge`.

## Fix

**Claim the pool's pending yield at the start of iDeposit, before the merge.** `iDeposit` now
calls `iClaimYield()` first whenever `totalSupply > 0`. Nothing else changes: same storage
layout, same external interface, and the first deposit into an empty pool skips the claim.
This is the fix STBL shipped
([commit 49b2ac2](https://github.com/USD-Pi-Protocol/stbl-contracts-evm-redemptions/commit/49b2ac21279c392f2d57b4da678903d05d79dcf3)),
as Cyfrin's verification describes it.

```diff
     function iDeposit(uint256 _id) internal {
-        _updateRewards(msg.sender); // snapshot at stale rewardIndex
-        // @> VULN: iDeposit never calls iClaimYield, so merge burns the pool NFT and strands its pending yield
+        if (totalSupply > 0) iClaimYield(); // FIX: flush pending yield into rewardIndex before merge burns the pool NFT
+        _updateRewards(msg.sender); // snapshot at the up-to-date rewardIndex
         NFTID = spliter.merge(NFTID, _id); // burns old NFTID
         userData[msg.sender].stableValueNet += MetaData.stableValueNet;
         totalSupply += MetaData.stableValueNet;
```

**Why it stops the exploit.** The loss needs `merge` to burn the pool NFT while 100 YLD is
still pending on it. With the fix, the deposit first claims that 100 YLD into the core and
raises `rewardIndex` to 0.1 per share over the existing 1,000 shares. Only then is the new
depositor snapshotted and the NFT merged, so `disableYield` moves 0 onto the burned id. The
existing LP harvests the full 100 YLD and the new depositor takes none of it. The exploit's own
check `require(stranded == YIELD, "stranded")` fails, so `run()` reverts with `stranded`.

**Provenance.** STBL's fix commit is in a repository that is not public, so the patch follows
Cyfrin's description of it: `iClaimYield` at the start of `iDeposit`, guarded by
`totalSupply > 0`, before the reward checkpoint and the merge. That is also the finding's
recommended mitigation, and the same change as the PoC's `RedemptionCoreFixed` control.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66732-pending-lp-yield-permanently-destroyed-in-stbl-redemption-co.sol](patch/src/test/66732-pending-lp-yield-permanently-destroyed-in-stbl-redemption-co.sol);
[test/66732-pending-lp-yield-permanently-destroyed-in-stbl-redemption-co_patch.sol](test/66732-pending-lp-yield-permanently-destroyed-in-stbl-redemption-co_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_deposit_destroys_pending_lp_yield` (control, original code) | PASS: 100 YLD stranded on the burned NFT, the LP is paid 0, `rewardIndex` stays 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `stranded`; replaying its calls, nothing is stranded, `rewardIndex` is 0.1e18, the LP harvests 100 YLD and the new depositor 0 |
| `test_patched_depositsAndYieldStillWork` (functionality) | PASS: first deposit into an empty pool skips the claim; 60 + 30 YLD are paid pro rata, 80 to the first LP and 10 to the second |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `iClaimYield()` call at the top
of `iDeposit`, before the merge.

## How to reproduce

```bash
cd 66732-pending-lp-yield-permanently-destroyed-in-stbl-redemption-co_exp
forge test -vv
```

`test_exploit_deposit_destroys_pending_lp_yield` asserts the 100 YLD is stranded and the LP is paid 0. `test_control_claim_before_deposit_pays_lp` asserts the claim-first path pays the LP 100 YLD. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66732-pending-lp-yield-permanently-destroyed-in-stbl-redemption-co.md
- Cyfrin report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-06-17-cyfrin-stbl-ess-v2.0.md
