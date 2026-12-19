// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): moveLiquidity reads
// pool.lenderInfo for the destination bucket after the move and stores that
// deposit time, the change Ajna shipped in ajna-core commit 7e35f4a. Everything
// else, including Exploit.run(), is the original attack.
import "../patch/src/test/20070-h-02-positionmanagers-moveliquidity-can-set-wrong-deposit-ti.sol";

// Patch verification for finding 20070 (PositionManager.moveLiquidity stamps a
// stale source depositTime and freezes LP moved into a later-bankrupt bucket).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/20070-h-02-positionmanagers-moveliquidity-can-set-wrong-deposit-ti_exp.sol.
//
// Run offline: forge test --offline -vv
contract AjnaWrongDepositTimePatchTest is Test {
    uint256 internal constant FROM = 1000;
    uint256 internal constant TO = 2000;
    uint256 internal constant LP = 50 ether;
    uint256 internal constant FROM_DEPOSIT_TIME = 100;
    uint256 internal constant TO_BANKRUPTCY = 500;

    /// Same attack, patched PositionManager: run() still requires the destination
    /// deposit time to be the stale source time 100. The pool's renewed time is
    /// 501, so that check reverts and the move rolls back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        PositionManager pm = e.pm();
        MockPool pool = e.pool();
        uint256 tokenId = e.tokenId();

        vm.expectRevert(bytes("stale depositTime copied"));
        e.run();

        (uint256 lps, uint256 dt) = pm.getPosition(tokenId, e.FROM());
        assertEq(lps, e.LP(), "source LP intact");
        assertEq(dt, e.FROM_DEPOSIT_TIME(), "source deposit time intact");
        (uint256 toLps, uint256 toDt) = pm.getPosition(tokenId, e.TO());
        assertEq(toLps, 0, "destination LP untouched");
        assertEq(toDt, 0, "no deposit time written");
        assertTrue(pm.hasIndex(tokenId, e.FROM()), "source index kept");
        assertFalse(pm.hasIndex(tokenId, e.TO()), "destination index not added");
        assertEq(pool.lenderLP(e.FROM(), address(pm)), e.LP(), "pool LP still on source");
        assertEq(pool.lenderLP(e.TO(), address(pm)), 0, "pool LP not left on destination");
        assertFalse(e.redeemBricked(), "freeze flag never set");

        // The source position is still redeemable: nothing was frozen.
        uint256[] memory idxs = new uint256[](1);
        idxs[0] = e.FROM();
        vm.prank(address(e));
        pm.redeemPositions(RedeemPositionsParams({tokenId: tokenId, pool: address(pool), indexes: idxs}));
    }

    /// Honest move into a bucket that defaulted after the source deposit.
    /// depositTime becomes bankruptcyTime + 1 and redeemPositions succeeds.
    function test_patched_bankruptDestinationStaysRedeemable() public {
        (MockPool pool, PositionManager pm, uint256 tokenId) = _move(TO_BANKRUPTCY);

        (uint256 fromLps,) = pm.getPosition(tokenId, FROM);
        assertEq(fromLps, 0, "source LP moved");
        assertFalse(pm.hasIndex(tokenId, FROM), "source index removed");
        assertTrue(pm.hasIndex(tokenId, TO), "destination index tracked");

        (uint256 toLps, uint256 toDt) = pm.getPosition(tokenId, TO);
        assertEq(toLps, LP, "destination LP");
        assertEq(toDt, TO_BANKRUPTCY + 1, "renewed past bankruptcy");
        (, uint256 poolTime) = pool.lenderInfo(TO, address(pm));
        assertEq(toDt, poolTime, "matches the pool");
        assertGt(toDt, TO_BANKRUPTCY, "not bankrupt");

        _redeem(pm, pool, tokenId, TO);
    }

    /// A destination with no bankruptcy keeps the source deposit time, and redeem works.
    function test_patched_healthyDestinationKeepsDepositTime() public {
        (MockPool pool, PositionManager pm, uint256 tokenId) = _move(0);

        (uint256 toLps, uint256 toDt) = pm.getPosition(tokenId, TO);
        assertEq(toLps, LP, "LP moved");
        assertEq(toDt, FROM_DEPOSIT_TIME, "source time kept");
        (, uint256 poolTime) = pool.lenderInfo(TO, address(pm));
        assertEq(toDt, poolTime, "matches the pool");

        _redeem(pm, pool, tokenId, TO);
    }

    function _move(uint256 toBankruptcy)
        internal
        returns (MockPool pool, PositionManager pm, uint256 tokenId)
    {
        pool = new MockPool();
        pm = new PositionManager();
        pool.setBucket(FROM, LP, 0, 0, LP);
        pool.setBucket(TO, 0, 0, toBankruptcy, 0);
        pool.setLenderLP(FROM, address(pm), LP, FROM_DEPOSIT_TIME);
        tokenId = pm.mint(address(pool), address(this));
        pm.seedPosition(tokenId, FROM, LP, FROM_DEPOSIT_TIME);
        pm.moveLiquidity(
            MoveLiquidityParams({
                tokenId: tokenId,
                pool: address(pool),
                fromIndex: FROM,
                toIndex: TO,
                expiry: type(uint256).max
            })
        );
    }

    function _redeem(PositionManager pm, MockPool pool, uint256 tokenId, uint256 index) internal {
        uint256[] memory idxs = new uint256[](1);
        idxs[0] = index;
        pm.redeemPositions(RedeemPositionsParams({tokenId: tokenId, pool: address(pool), indexes: idxs}));
    }
}
