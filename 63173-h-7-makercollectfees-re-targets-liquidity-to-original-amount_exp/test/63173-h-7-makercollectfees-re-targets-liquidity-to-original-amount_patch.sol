// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MakerFacet.adjustMaker now
// sets asset.liq to targetLiq, as Ammplify did in PR #31 (commit 3e27c9e). collectFees is
// unchanged: it still re-targets asset.liq, which is now the latest adjusted amount.
// The Exploit and the run it performs are byte-for-byte the vulnerable file.
import "../patch/src/test/63173-h-7-makercollectfees-re-targets-liquidity-to-original-amount.sol";

// Patch verification for finding 63173 (Ammplify H-7, collectFees re-targets the
// creation liquidity after adjustMaker). The control (the position snaps back from
// 100e18 to 300e18 on the original code) is the PoC's own test,
// test/63173-h-7-makercollectfees-re-targets-liquidity-to-original-amount_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63173PatchTest is Test {
    /// Same run, patched facet: adjustMaker records 100e18 as asset.liq, so the run's
    /// check that the stored liq is still the original 300e18 fails and the run reverts.
    /// The same sequence replayed by hand shows collectFees leaves the position at 100e18.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MakerFacet maker = e.maker();

        vm.expectRevert(bytes("stored still original"));
        e.run();

        // The run was rolled back: no asset created, nothing re-targeted.
        assertEq(e.assetId(), 0, "no asset id recorded");
        assertEq(e.liqAfterCollect(), 0, "no collect recorded");
        assertEq(maker.nextId(), 1, "no asset created");

        // Replay the run's sequence on the patched facet: create 300e18, reduce to
        // 100e18, fund the diamond with 1e20, collect fees.
        uint256 id = maker.newMaker(address(this), 300e18);
        maker.adjustMaker(id, 100e18);
        assertEq(maker.liveLiqOf(id), 100e18, "live after adjust");
        assertEq(maker.storedLiqOf(id), 100e18, "asset.liq follows the adjust");

        maker.fundDiamond(1e20);
        maker.collectFees(id);

        assertEq(maker.liveLiqOf(id), 100e18, "position stays at 100e18 after collectFees");
        assertEq(maker.storedLiqOf(id), 100e18, "stored liq unchanged");
        assertEq(maker.diamondBalance(), 1e20, "no liquidity minted from the diamond");
        assertEq(maker.userPaidOnCollect(), 0, "user charged nothing");
        assertFalse(maker.collectWouldNeedUserPay(), "no unexpected payment needed");
        console2.log("patched live liq after collectFees");
        console2.log(maker.liveLiqOf(id));
    }

    /// collectFees on an unadjusted position keeps its creation size, and after any
    /// sequence of adjusts (down, then up) it keeps the latest adjusted size.
    function test_patched_collectKeepsAdjustedLiquidity() public {
        MakerFacet maker = new MakerFacet();
        maker.fundDiamond(1e20);

        // Never adjusted: collect keeps the creation amount.
        uint256 a = maker.newMaker(address(this), 300e18);
        maker.collectFees(a);
        assertEq(maker.liveLiqOf(a), 300e18, "unadjusted position unchanged");

        // Adjust down, collect: stays down.
        uint256 b = maker.newMaker(address(this), 300e18);
        maker.adjustMaker(b, 50e18);
        maker.collectFees(b);
        assertEq(maker.liveLiqOf(b), 50e18, "reduced position stays reduced");

        // Adjust up, collect: stays up (no silent shrink back to 50e18 or 300e18).
        maker.adjustMaker(b, 500e18);
        maker.collectFees(b);
        assertEq(maker.liveLiqOf(b), 500e18, "increased position stays increased");
        assertEq(maker.storedLiqOf(b), 500e18, "asset.liq is the latest target");

        // Collecting twice is idempotent and never touches the diamond's balance.
        maker.collectFees(b);
        assertEq(maker.liveLiqOf(b), 500e18, "second collect idempotent");
        assertEq(maker.diamondBalance(), 1e20, "diamond balance untouched by collects");
        assertEq(maker.userPaidOnCollect(), 0, "no charge on collect");
    }
}
