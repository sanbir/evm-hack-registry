# Plaza: a flash-minted bond balance takes all 1000 coupons

> **Vulnerability classes:** `vuln/governance/flash-loan-attack` · `vuln/logic/reward-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49235-h-6-malicious-user-can-leverage-flash-loans-to-claim-all-cou.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 coupons claimed by a flash mint. The existing 100-bond holder is paid 0 |
| **Vulnerable contract** | `BondToken.getIndexedUserAmount` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `startAuction` indexes the live bond balance, so a same-transaction mint is paid |

## TL;DR

Anyone can call `startAuction` once `distributionPeriod` has passed. This pool uses a period of 0, so the check passes in the deployment block. `getIndexedUserAmount` adds `balance * sharesPerToken` for each period since the user was last updated, and `balance` is the live balance. A flash loan mints 1000 bonds, `startAuction` records 1e18 shares per bond, and the attacker claims all 1000 coupons, then burns the bonds. The holder who already had 100 bonds is paid 0 because the distributor is empty. A snapshot taken before the mint pays that holder 100 and the attacker 0.

## Background

Sherlock's December 2024 Plaza Finance contest, issue 725, H-6. `Pool.startAuction` calls `BondToken.increaseIndexedAssetPeriod`. `Distributor.claim` pays one coupon per indexed share. The report's attack is one transaction: flash-mint bonds, start the auction, distribute, claim, burn, repay.

## The vulnerable code

```solidity
for (uint256 i = userPool.lastUpdatedPeriod; i < period; i++) {
    // @> VULN: the live bond balance is indexed for the period, so a same-transaction flash mint is paid
    shares += (balance * sharesPerTokenAt[i]) / (10 ** SHARES_DECIMALS);
}
```

`startAuction` stores `sharesPerToken` for the current period and increments the period. The claim then walks that period with whatever `balanceOf` is at claim time. The flash-minted 1000 bonds are still held, so the shares equal the full 1000 coupon distribution.

## Root cause

The index uses the balance at claim time, not a balance snapshotted before the auction. `startAuction` is permissionless, so the mint and the period change fit in one transaction. `distributionPeriod` of 0 makes the timestamp check true without warping the clock.

## Preconditions

- An existing holder has 100 bonds. The distributor will receive 1000 coupons.
- `sharesPerToken` is 1e18, so one bond earns one coupon share.
- `lastDistribution` is 0 and `distributionPeriod` is 0. `block.timestamp` is 1, and `auctionPeriod` still covers this block.

## Attack walkthrough

1. The flash lender mints 1000 bonds to the attacker.
2. `startAuction` passes both time checks and stores the share index.
3. `distribute` moves 1000 coupons into the distributor.
4. The indexed share math credits the 1000-bond live balance.
5. The attacker is paid 1000 coupons, then burns the bonds to repay the flash loan.
6. The original holder's claim pays 0. Their 100 bonds are still in the wallet.
7. The control snapshots balances before the mint. The holder receives 100 coupons and the attacker receives 0.

## Diagrams

```mermaid
flowchart TD
    A["Holder already has 100 bonds"] --> B["Flash loan mints 1000 bonds"]
    B --> C["startAuction stores sharesPerToken and advances the period"]
    C --> D["VULN indexes the live 1000 bond balance"]
    D --> E["Attacker claims 1000 coupons and burns the bonds"]
    E --> F["Existing holder is paid 0"]
    A --> G["Control snapshots the 100 bonds before the mint"]
    G --> H["Control pays the holder 100 and the attacker 0"]
```

## Impact

The existing holder receives none of the 1000 coupons. The attacker keeps the coupons after the flash loan is repaid. Every later distribution can be taken the same way by minting just before `startAuction`.

## Remediation

Snapshot bond balances before the period is closed, and pay from that snapshot. Do not let an arbitrary caller turn the period in the same transaction that minted the balance being indexed.

## Fix

**Freeze bond mints and burns for 3 blocks after a coupon period is turned.** Turning the period
(`increaseIndexedAssetPeriod`, which `startAuction` calls) now sets
`transfersResumeBlock = block.number + 3`, and `mint` / `burn` revert with
`AuctionRecentlyStarted` until that block. Nothing else changes: the share math, `Pool`,
`Distributor` and the external interface are as before; one constant and one state variable are
added after the last existing variable. This is the flash-loan protection Plaza shipped
(the verified [bondETH `BondToken` implementation on Base](https://basescan.org/address/0x51c5d0648648f789ab0dfcf91325332bf91069f1#code)).

```diff
     mapping(address => IndexedUserAssets) public userAssets;
+    // FIX: bond balances are frozen for a few blocks after a period is turned (Plaza's flash-loan protection)
+    uint256 public constant AUCTION_START_TRANSFERS_PAUSE = 3;
+    uint256 public transfersResumeBlock;
 
     function mint(address to, uint256 amount) external {
+        require(block.number >= transfersResumeBlock, "AuctionRecentlyStarted"); // FIX
         balanceOf[to] += amount;
@@
     function burn(address from, uint256 amount) external {
+        require(block.number >= transfersResumeBlock, "AuctionRecentlyStarted"); // FIX
         balanceOf[from] -= amount;
     }
@@
     function increaseIndexedAssetPeriod(uint256 sharesPerToken) external {
         sharesPerTokenAt[currentPeriod] = sharesPerToken;
         currentPeriod += 1;
+        transfersResumeBlock = block.number + AUCTION_START_TRANSFERS_PAUSE; // FIX: no mint/burn until 3 blocks later
     }
```

**Why it stops the exploit.** The attack only pays if the bonds minted for the claim are returned
in the same transaction. The flash mint itself still succeeds, because no period has been turned
yet. Once `startAuction` turns the period inside the callback, the `burn` that repays the loan
reverts with `AuctionRecentlyStarted`. `FlashBond` reports the failed callback as `callback`, and
the whole transaction is rolled back: the period turn, the distribution and the 1000-coupon claim.
The attacker ends with 0 coupons, the pool keeps all 1000, and the holder keeps 100 bonds. Bonds
bought before the auction starts still earn coupons, but they must stay held until the pause ends,
which a flash loan cannot do.

**Provenance.** Sherlock's judging thread says the team fixed the issue in
`Convexity-Research/plaza-evm` PR 162. That repository is private, so the diff was taken from the
code Plaza deployed: in the verified `BondToken` on Base, `_update` (mint, burn and transfer) reverts
with `AuctionRecentlyStarted` while `auctionStartBlock + auctionStartTransfersPause > block.number`
(the pause is initialised to 3), and `Pool.startAuction` calls `bondToken.setAuctionStartBlock(block.number)`.
The model has three differences. Its `BondToken` has no `_update`, so the check guards `mint` and
`burn`, its only balance changes. The start block is recorded in `increaseIndexedAssetPeriod`, the
call `startAuction` already makes, not in a separate pool-only setter, because the model leaves
out roles. The check is stored as the block where transfers resume, because the model runs at block
0, where Plaza's form (start block defaulting to 0) would also block the deployment's own mints.
The report's recommendation ("not allowing anyone to turn over a period, or apply some kind of
snapshot protection") is met by the same mechanism: balances cannot change between the snapshot
and the end of the auction-start transaction.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49235-h-6-malicious-user-can-leverage-flash-loans-to-claim-all-cou.sol](patch/src/test/49235-h-6-malicious-user-can-leverage-flash-loans-to-claim-all-cou.sol);
[test/49235-h-6-malicious-user-can-leverage-flash-loans-to-claim-all-cou_patch.sol](test/49235-h-6-malicious-user-can-leverage-flash-loans-to-claim-all-cou_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_flash_mint_takes_every_coupon` (control, original code) | PASS: attacker holds 1000 coupons, the 100-bond holder is paid 0, flash bonds repaid |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `callback`; attacker 0 coupons, pool keeps 1000, distributor 0, holder keeps 100 bonds, period not turned |
| `test_patched_holderIsPaidAfterAuction` (distribution still works) | PASS: `startAuction`, `distribute`, and the 100-bond holder is paid 100 coupons |
| `test_patched_mintBurnPausedOnlyBriefly` (pause window) | PASS: mint and burn revert for the 3 blocks after a period turn, then work again |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `BondToken`. "Go to the fix" stops on the `burn` check that reverts.

## How to reproduce

```bash
cd 49235-h-6-malicious-user-can-leverage-flash-loans-to-claim-all-cou_exp
forge test -vv
```

`test_exploit_flash_mint_takes_every_coupon` asserts the attacker holds 1000 coupons, the holder is paid 0, and the bond flash loan is repaid. `test_control_snapshot_pays_the_existing_holder` asserts the holder receives 100 and the post-snapshot mint receives 0. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49235-h-6-malicious-user-can-leverage-flash-loans-to-claim-all-cou.md
- Sherlock issue 725: https://github.com/sherlock-audit/2024-12-plaza-finance-judging/issues/725
