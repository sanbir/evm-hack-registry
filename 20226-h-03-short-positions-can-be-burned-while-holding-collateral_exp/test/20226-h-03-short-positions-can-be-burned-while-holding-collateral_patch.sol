// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched ShortToken: adjustPosition burns the position only when shortAmount
// and collateralAmount are both 0 (Code4rena H-03). The Exploit and the rest
// of the file are unchanged, including the require()s in run() that assert the bug.
import "../patch/src/test/20226-h-03-short-positions-can-be-burned-while-holding-collateral.sol";

// The control (the attack locks collateral on the original code) is
// test/20226-h-03-short-positions-can-be-burned-while-holding-collateral_exp.sol.
// Both files define the same contract names, so they cannot be imported together.
//
// Run offline:
//   forge test --offline -vv
contract ShortBurnWithCollateralPatchTest is Test {
    /// Same attack, patched ShortToken. run() still closes the short while keeping
    /// collateral, but the position is not burned, so the exploit's own check reverts
    /// and the 1e15 sUSD is never locked.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockERC20 susd = exploit.susd();
        ShortCollateral sc = exploit.shortCollateral();
        address victim = address(exploit.victim());
        uint256 collateral = exploit.COLLATERAL();

        assertEq(susd.balanceOf(victim), collateral, "setup: victim funded");
        assertEq(susd.balanceOf(address(sc)), 0, "setup: custody empty");

        vm.expectRevert(bytes("position was not burned"));
        exploit.run();

        // The revert rolls the open and the close back. Nothing is locked.
        assertEq(susd.balanceOf(victim), collateral, "victim still holds 1e15");
        assertEq(susd.balanceOf(address(sc)), 0, "custody still empty");
        assertEq(exploit.positionId(), 0, "no position left from the reverted run");
        console2.log("victim sUSD after reverted attack", susd.balanceOf(victim));
        console2.log("custody sUSD after reverted attack", susd.balanceOf(address(sc)));
    }

    /// Honest closes still work. A full withdrawal burns the NFT and returns the
    /// collateral. Zeroing the short while keeping collateral does not burn, and
    /// that residual can be withdrawn afterwards.
    function test_patched_residualCollateralStaysWithdrawable() public {
        Exploit exploit = new Exploit();
        MockERC20 susd = exploit.susd();
        ShortToken st = exploit.shortToken();
        ShortCollateral sc = exploit.shortCollateral();
        Victim victim = exploit.victim();
        uint256 shortAmt = exploit.SHORT_AMOUNT();
        uint256 collateral = exploit.COLLATERAL();

        // Full close that also withdraws every unit of collateral: burn, funds back.
        uint256 idFull = victim.openShort(address(susd), shortAmt, collateral);
        assertEq(st.ownerOf(idFull), address(victim), "full: minted to victim");
        victim.closeShort(idFull, shortAmt, collateral);
        vm.expectRevert(bytes("NOT_MINTED"));
        st.ownerOf(idFull);
        assertEq(susd.balanceOf(address(victim)), collateral, "full: collateral returned");
        assertEq(susd.balanceOf(address(sc)), 0, "full: custody empty");
        assertEq(st.totalShorts(), 0, "full: shorts cleared");

        // Same user, second position: withdraw half, then zero the short with the
        // other half still posted, then withdraw that half.
        susd.mint(address(victim), collateral);
        uint256 id = victim.openShort(address(susd), shortAmt, collateral);
        victim.closeShort(id, shortAmt / 2, collateral / 2);
        assertEq(st.ownerOf(id), address(victim), "partial: still owned");
        (, uint256 remShort, uint256 remColl,) = st.shortPositions(id);
        assertEq(remShort, shortAmt / 2, "partial: half the short remains");
        assertEq(remColl, collateral / 2, "partial: half the collateral remains");
        assertEq(susd.balanceOf(address(victim)), collateral + collateral / 2, "partial: half withdrawn");
        assertEq(susd.balanceOf(address(sc)), collateral / 2, "partial: half in custody");

        victim.closeShort(id, shortAmt / 2, 0);
        assertEq(st.ownerOf(id), address(victim), "zero short: NFT kept");
        (, remShort, remColl,) = st.shortPositions(id);
        assertEq(remShort, 0, "zero short: size is 0");
        assertEq(remColl, collateral / 2, "zero short: residual collateral recorded");
        assertEq(susd.balanceOf(address(sc)), collateral / 2, "zero short: residual still in custody");
        assertEq(st.totalShorts(), 0, "zero short: book is flat");

        victim.closeShort(id, 0, collateral / 2);
        vm.expectRevert(bytes("NOT_MINTED"));
        st.ownerOf(id);
        assertEq(susd.balanceOf(address(victim)), collateral * 2, "residual withdrawn");
        assertEq(susd.balanceOf(address(sc)), 0, "custody cleared");
        console2.log("victim sUSD after residual withdrawal", susd.balanceOf(address(victim)));
        console2.log("custody sUSD after residual withdrawal", susd.balanceOf(address(sc)));
    }
}
