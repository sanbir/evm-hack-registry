# STBL: mergeLot burns the NFT before the 40 of accrued yield can be claimed

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/incorrect-order-of-operations

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66735-stbl-ess-nft-vault1-vault-mergelot-skips-yield-claim-before.md -->
<!-- date: 2026-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 40 reward tokens stay in the YieldDistributor. `claim` on the burned NFT reverts |
| **Vulnerable contract** | `Vault.mergeLot` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2026-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Merge burns the NFT, which sets `isDisabled`, before yield is transferred |

## TL;DR

`mergeLot` calls `SplitMerge.merge` without claiming yield. `merge` burns both NFTs, which sets `isDisabled`, and only then `disableYield` snapshots `earned` without transferring it. `claim` on the burned id reverts `STBL_YLDDisabled`. The 40 reward tokens stay in the distributor, and the new NFT starts at earned 0. Claiming both ids before `merge` pays the 40 and leaves the distributor empty.

## Background

Cyfrin's June 2026 STBL ESS review, reported by Stalin. `STBL_ESS_NFT_Vault1._Vault_mergeLot` delegates to `STBL_YLD_SplitMerge.merge`. The withdraw path already claims before `disableStaking`. STBL fixed the merge path in commit `4a7ed80`.

## The vulnerable code

```solidity
function mergeLot(uint256 lotA, uint256 lotB) external returns (uint256 merged) {
    // @> VULN: merge burns both NFTs before any yield claim, stranding earned rewards
    merged = splitMerge.merge(msg.sender, lotA, lotB);
    lastMerged = merged;
}
```

Inside `merge`, `YLD.burn` runs before `Issuer.disableYield`. `disableStaking` keeps `earned[id]` and zeroes only the staking balance.

## Root cause

The burn and the claim are ordered the wrong way. The burn is what makes the claim revert, and the snapshot that preserves `earned` does not move the tokens. After the burn there is no id that can still call `claim` for those rewards.

## Preconditions

- NFT 11 has `earned` of 40 reward tokens sitting in the distributor.
- The owner calls `mergeLot(11, 12)`.
- `claim` reverts when `isDisabled` is true.

## Attack walkthrough

1. `distribute` pulls 40 reward tokens into the distributor and sets `earned[11] = 40`.
2. The owner merges the two lots. `mergeLot` does not claim.
3. `merge` burns NFT 11, then `disableStaking` leaves `earned[11]` at 40 and pays nothing.
4. The merged NFT's earned balance is 0.
5. `claim(11)` reverts because the NFT is disabled.
6. The distributor still holds 40 and the owner holds 0.
7. The control claims both ids first. The vault receives 40 and the distributor balance is 0, then the burn runs.

## Diagrams

```mermaid
flowchart TD
    A["NFT 11 has 40 reward tokens accrued"] --> B["Owner calls mergeLot"]
    B --> C["VULN merge burns the NFT before any claim"]
    C --> D["disableStaking keeps earned at 40 and transfers nothing"]
    D --> E["claim reverts STBL_YLDDisabled and 40 stays in the distributor"]
    B --> F["Control claims both ids first"]
    F --> G["Control vault receives 40 and the distributor is empty"]
```

## Impact

The lot owner loses the 40 reward tokens that had already accrued. They are not forwarded to the merged NFT. They remain in the YieldDistributor and every claim on the burned id reverts. The control pays the 40 before the burn.

## Remediation

Call the yield claim for both input lots inside `mergeLot` before `SplitMerge.merge`, which is the order `iWithdraw` already uses and the order applied in commit `4a7ed80`.

## Fix

**Claim the yield of both lots before merging them.** `mergeLot` now calls a small `_claimYield` helper on `lotA` and `lotB` before `SplitMerge.merge`. The helper claims the lot's `earned` from the YieldDistributor and forwards it to the caller. No state variable, constructor or external function changes. This is the fix STBL shipped ([commit 4a7ed80](https://github.com/USD-Pi-Protocol/stbl-contracts-evm-ess-common/commit/4a7ed809e053d739cd47c4c3a283988b2076a751)).

```diff
     function mergeLot(uint256 lotA, uint256 lotB) external returns (uint256 merged) {
-        // @> VULN: merge burns both NFTs before any yield claim, stranding earned rewards
+        // FIX: claim the yield of both input lots before merge burns their NFTs
+        _claimYield(lotA);
+        _claimYield(lotB);
         merged = splitMerge.merge(msg.sender, lotA, lotB);
         lastMerged = merged;
     }
+
+    function _claimYield(uint256 lot) internal {
+        YieldDistributor dist = splitMerge.issuer().dist();
+        uint256 amount = dist.earned(lot);
+        dist.claim(lot);
+        dist.reward().transfer(msg.sender, amount);
+    }
```

**Why it stops the exploit.** The loss came from `merge` burning NFT 11, which sets `isDisabled`, while `earned[11]` was still 40. Now `claim(11)` runs first, while the NFT is live: it passes the `isDisabled` check, zeroes `earned[11]` and moves the 40 reward tokens out of the distributor to the lot owner. When `merge` burns the NFT there is nothing left on it. In the same attack, the PoC's own check that 40 is still earned on NFT 11 fails, so `Exploit.run()` reverts with `still earned`. The same merge without the PoC's checks pays the owner 40 and leaves the distributor at 0.

**Provenance.** Cyfrin recommended calling `_Vault_claimYield` for both input lots in `_Vault_mergeLot` before `SplitMerge.merge`. STBL fixed it in commit `4a7ed80`, and Cyfrin's verification note says `_Vault_mergeLot` now does exactly that. The commit's repository is not publicly readable, so the code here follows that description. The PoC's `Vault` has no `_Vault_claimYield`, so `_claimYield` reaches the distributor through `splitMerge.issuer().dist()` instead of adding state, and pays the claimed amount to the caller, the lot owner.

**Verified with Foundry.** Patched source: [patch/src/test/66735-stbl-ess-nft-vault1-vault-mergelot-skips-yield-claim-before.sol](patch/src/test/66735-stbl-ess-nft-vault1-vault-mergelot-skips-yield-claim-before.sol). Tests: [test/66735-stbl-ess-nft-vault1-vault-mergelot-skips-yield-claim-before_patch.sol](test/66735-stbl-ess-nft-vault1-vault-mergelot-skips-yield-claim-before_patch.sol).

```bash
cd 66735-stbl-ess-nft-vault1-vault-mergelot-skips-yield-claim-before_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_merge_strands_40_reward_on_the_burned_nft` (control, original code) | PASS: `earned[11]` stays 40, the distributor holds 40, the owner gets 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `still earned`; the distributor holds 0 and the owner keeps its 40 |
| `test_patched_mergePaysAccruedYieldToOwner` (functionality) | PASS: the merge pays the owner 40, the distributor ends at 0, `earned[11]` is 0, both inputs are burned |
| `test_patched_mergeWithoutYieldStillWorks` (functionality) | PASS: merging lots with no yield mints id 1 and records `lastMerged` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" jumps to the `_claimYield(lotA)` call that pays out the 40 before the burn.

## How to reproduce

```bash
cd 66735-stbl-ess-nft-vault1-vault-mergelot-skips-yield-claim-before_exp
forge test -vv
```

`test_exploit_merge_strands_40_reward_on_the_burned_nft` asserts 40 still earned and 40 held by the distributor. `test_control_claim_before_merge_pays_the_40` asserts the vault receives 40 and the distributor is empty. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66735-stbl-ess-nft-vault1-vault-mergelot-skips-yield-claim-before.md
- Cyfrin report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-06-17-cyfrin-stbl-ess-v2.0.md
- Fix: https://github.com/USD-Pi-Protocol/stbl-contracts-evm-ess-common/commit/4a7ed809e053d739cd47c4c3a283988b2076a751
