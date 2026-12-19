// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched PositionManager: moveLiquidity reverts with RemovePositionFailed unless
// moveQuoteToken redeems the whole memorialized LP (Ajna ajna-core 0f59e780, L345).
import "../patch/src/test/20069-h-01-positionmanagers-moveliquidity-can-freeze-funds-by-remo.sol";

// The control (the partial move freezes residual LP on the original code) is
// test/20069-h-01-positionmanagers-moveliquidity-can-freeze-funds-by-remo_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract AjnaMoveLiquidityPartialFreezePatchTest is Test {
    /// Same attack, patched PositionManager: the partial move reverts and the
    /// 100e18 LP stays tracked at fromIndex.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        uint256 tokenId = e.tokenId();
        PositionManager pm = e.pm();
        MockPool pool = e.pool();

        vm.expectRevert(PositionManager.RemovePositionFailed.selector);
        e.run();

        (uint256 residual,) = pm.getPosition(tokenId, e.FROM());
        (uint256 moved,) = pm.getPosition(tokenId, e.TO());
        assertEq(residual, e.TOTAL_LP(), "from LP unchanged");
        assertEq(moved, 0, "nothing credited to toIndex");
        assertTrue(pm.hasIndex(tokenId, e.FROM()), "fromIndex still tracked");
        assertFalse(pm.hasIndex(tokenId, e.TO()), "toIndex not added");
        assertEq(pm.redeemResidual(tokenId, e.FROM()), e.TOTAL_LP(), "residual still redeemable");
        assertEq(pool.lenderLP(e.FROM(), address(pm)), e.TOTAL_LP(), "pool LP stays at fromIndex");
        assertEq(pool.lenderLP(e.TO(), address(pm)), 0, "pool LP not moved");
    }

    /// A bucket that can cover the whole position still moves all of the LP.
    function test_patched_fullMoveClearsAndTracksDestination() public {
        MockPool pool = new MockPool();
        PositionManager pm = new PositionManager();
        uint256 from = 1;
        uint256 to = 2;
        uint256 lp = 10 ether;
        pool.setBucket(from, lp, 0, 0, lp);
        pool.setBucket(to, 0, 0, 0, 0);
        pool.setLenderLP(from, address(pm), lp);
        uint256 tokenId = pm.mint(address(pool), address(this));
        pm.seedPosition(tokenId, from, lp, 1);

        pm.moveLiquidity(
            MoveLiquidityParams({
                tokenId: tokenId,
                pool: address(pool),
                fromIndex: from,
                toIndex: to,
                expiry: type(uint256).max
            })
        );

        (uint256 residual,) = pm.getPosition(tokenId, from);
        (uint256 moved,) = pm.getPosition(tokenId, to);
        assertEq(residual, 0, "no residual on full move");
        assertEq(moved, lp, "all moved");
        assertFalse(pm.hasIndex(tokenId, from), "from dropped");
        assertTrue(pm.hasIndex(tokenId, to), "to added");
        assertEq(pool.lenderLP(from, address(pm)), 0, "pool from LP cleared");
        assertEq(pool.lenderLP(to, address(pm)), lp, "pool to LP credited");
    }
}
