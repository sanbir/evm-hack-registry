# Phi updateArtSettings — a post-mint royalty hike takes 1000e18 of a sale

> **Vulnerability classes:** vuln/access-control/broken-logic · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41093-h-07-unrestricted-changes-to-token-settings-allow-artists-to.md -->
<!-- date: 2024-08 -->

## Key info

| | |
|---|---|
| **Protocol** | Phi |
| **Finding** | Code4rena 2024-08 Phi H-07, AuditVault 41093 |
| **Vulnerable code** | `PhiFactory.updateArtSettings` |
| **Harm** | Artist takes 1000e18 of a 1000e18 sale. The seller receives 0. Frozen at 500 bps, the artist would get 50e18 and the seller 950e18 |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

`updateArtSettings` is gated by `onlyArtCreator` and nothing else. After a holder has minted, the artist can still change royalty, soulbound, and the URI. This run keeps soulbound off and changes the royalty from 500 bps to 10000 bps.

A secondary sale of 1000e18 then pays the artist the entire price. The seller, who minted under a 5% royalty, receives 0. The control freezes settings once `numberMinted > 0`. The same sale pays 50e18 to the artist and 950e18 to the seller.

## The vulnerable code

The royalty write is the audited unrestricted update. The assignments above it are the same post-mint edit.

```solidity
art.soulBounded = soulBounded_;
art.uri = url_;

uint256 tokenId = 1;
// @> VULN: royalty is rewritten after mint, so the next sale pays the new rate.
artNft.updateRoyalties(tokenId, configuration);
```

The control reverts with `frozen` when `numberMinted > 0`, before these stores.

## Root cause

`onlyArtCreator` checks that the caller is the artist. It does not check that the art is still unminted, and it does not cap `royaltyBPS`. EIP-2981 `royaltyInfo` multiplies the stored bps by the sale price. A marketplace that honors it will pay the rate that is current at sale time, not the rate the holder saw at mint.

## Preconditions

The artist created the art at 500 bps and one NFT was minted to a holder. The artist later calls `updateArtSettings` with `royaltyBPS = 10000` and the same recipient. A buyer then pays 1000e18 on a royalty-aware sale. The artist is the creator. The harm is not an admin key with no fund effect: the sale proceeds move.

## Attack walkthrough

1. The holder already owns the NFT minted at 500 bps.
2. The artist calls `updateArtSettings`. The factory writes the new royalty onto the NFT.
3. A buyer pays 1000e18. `royaltyInfo` returns a 1000e18 cut.
4. The artist receives 1000e18. The seller receives 0.

The frozen factory rejects step 2. The sale then pays 50e18 and 950e18.

## Diagrams

```mermaid
flowchart TD
    A["Holder minted at 500 bps"] --> B["Artist calls updateArtSettings"]
    B --> C["VULN: updateRoyalties sets 10000 bps"]
    C --> D["Buyer pays 1000e18"]
    D --> E["royaltyInfo returns the whole price"]
    E --> F["Artist receives 1000e18 and the seller receives 0"]
```

## Impact

The seller loses 950e18 of proceeds on this 1000e18 sale, and the artist extracts 1000e18 instead of the 50e18 the mint-time royalty promised. The same setter can also flip soulbound and lock a token the holder bought as transferable. This reproduction shows the royalty, because that is the setting that moves funds.

## Remediation

Freeze royalty, soulbound, and URI once `numberMinted > 0`, or cap `royaltyBPS` and apply the cap to royalties that already exist. The control uses the freeze.

## Fix

**Cap royalty at 20% and stop soulbound and URI updates.** `updateArtSettings` reverts when `royaltyBPS` is above 2000 and no longer stores `soulBounded` or `uri`. `url_` and `soulBounded_` stay in the ABI and are ignored. Storage layout is unchanged. The `corrected` freeze is still there for that control path.

```diff
     function updateArtSettings(
         uint256,
-        string memory url_,
+        string memory, /* url_ */
         address receiver_,
         uint256 maxSupply_,
         uint256 mintFee_,
         uint256 startTime_,
         uint256 endTime_,
-        bool soulBounded_,
+        bool, /* soulBounded_ */
         RoyaltyConfiguration memory configuration
     ) external {
         require(art.artist == msg.sender, "creator");
         if (corrected && art.numberMinted > 0) {
             revert("frozen");
         }
+        // FIX: royalty cannot exceed 20% (2000 bps). Above that the update reverts.
+        if (configuration.royaltyBPS > 2_000) revert("cap");
         if (receiver_ == address(0)) revert("zero");
         if (endTime_ < startTime_) revert("range");
         if (endTime_ < block.timestamp) revert("past");
         if (art.numberMinted > maxSupply_) revert("supply");

         art.receiver = receiver_;
         art.maxSupply = maxSupply_;
         art.mintFee = mintFee_;
         art.startTime = startTime_;
         art.endTime = endTime_;
-        art.soulBounded = soulBounded_;
-        art.uri = url_;
+        // FIX: soulbound and the URI are not updated. They stay as set at creation.

         uint256 tokenId = 1;
-        // @> VULN: royalty is rewritten after mint, so the next sale pays the new rate.
         artNft.updateRoyalties(tokenId, configuration);
     }
```

**Why it stops the exploit.** The artist calls `updateArtSettings` with `royaltyBPS` 10000 after one mint. `configuration.royaltyBPS > 2_000` reverts with `cap`. `go()` catches that and leaves `updated` false. The sale quotes the original 500 bps, which pays the artist 50e18 and the seller 950e18. `run()` requires `updated` and reverts with `updated`, so that sale is rolled back: the artist holds 0, the seller holds 0, the buyer still has 1000e18, and the royalty stays 500 bps. A direct `go()` without that require commits the 50e18 / 950e18 split.

**Provenance.** This is the plan Phi's sponsor stated on [H-07](https://github.com/code-423n4/2024-08-phi-findings/issues/14#issuecomment-2334534792): remove soulbound and URI updates, and cap royalty at about 20%. No fix commit is in `code-423n4/2024-08-phi`; the contest `main` still writes `soulBounded`, `uri`, and an uncapped configuration. 2000 bps is 20%; the comment did not give an exact constant. The reproduction's control freezes every field once `numberMinted > 0`, and that path stays. On the vulnerable deployment a post-mint change from 500 bps to 2000 bps still succeeds, which is the bound the sponsor accepted. The warden's recommendation was to limit when these settings can change, with a royalty cap as the example.

**Verified with Foundry.** The patched copy is [patch/src/test/41093-h-07-unrestricted-changes-to-token-settings-allow-artists-to.sol](patch/src/test/41093-h-07-unrestricted-changes-to-token-settings-allow-artists-to.sol). [test/41093-h-07-unrestricted-changes-to-token-settings-allow-artists-to_patch.sol](test/41093-h-07-unrestricted-changes-to-token-settings-allow-artists-to_patch.sol) runs the same `Exploit` against it. The original [test/41093-h-07-unrestricted-changes-to-token-settings-allow-artists-to_exp.sol](test/41093-h-07-unrestricted-changes-to-token-settings-allow-artists-to_exp.sol) is the control.

```bash
cd 41093-h-07-unrestricted-changes-to-token-settings-allow-artists-to_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_artist_takes_the_whole_sale` (control, original code) | PASS: royalty 10000 bps, artist 1000e18, seller 0 |
| `test_control_frozen_royalty_pays_50e18` (control, original code) | PASS: post-mint edit reverts, royalty stays 500 bps, artist 50e18, seller 950e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `updated`; artist 0, seller 0, buyer keeps 1000e18, royalty stays 500 bps; direct `go()` pays artist 50e18 and seller 950e18 |
| `test_patched_cappedRoyaltyUpdateLeavesSoulboundAndUri` (functionality) | PASS: 2000 bps is stored and soulbound and the URI stay at creation; 2001 bps and 10000 bps revert `cap`; a 1000e18 sale pays the artist 200e18 and the seller 800e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed factory. "Go to the fix" stops on the `royaltyBPS > 2000` check that reverts the 10000 bps edit.

## How to reproduce

```bash
cd 41093-h-07-unrestricted-changes-to-token-settings-allow-artists-to_exp
forge test -vv
```

The exploit test asserts a 1000e18 artist balance and a 0 seller balance. The control test asserts 50e18 and 950e18.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/41093-h-07-unrestricted-changes-to-token-settings-allow-artists-to.md
- Code4rena report: https://code4rena.com/reports/2024-08-phi
- Audited factory: https://github.com/code-423n4/2024-08-phi/blob/8c0985f7a10b231f916a51af5d506dd6b0c54120/src/PhiFactory.sol
