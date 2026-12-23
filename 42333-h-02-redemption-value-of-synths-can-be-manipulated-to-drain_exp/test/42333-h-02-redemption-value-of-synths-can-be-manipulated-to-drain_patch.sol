// SPDX-License-Identifier: MIT
pragma solidity =0.8.9;

import "forge-std/Test.sol";
// PATCHED copy of the PoC's contracts: VaderPoolV2 has no external mintSynth /
// burnSynth (Vader commit 05634e2 removed synths from the pool).
import "../patch/src/test/42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain.sol";

// Patch verification for finding 42333 (H-02). The control (the attack succeeds
// on the original code) is the PoC's own test,
// test/42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain_exp.sol.
//
// Run offline: forge test --offline -vv
contract VaderSynthRemovalPatchTest is Test {
    /// Same recorded call, patched pool: the exploit's mintSynth call matches
    /// no external function, so run() reverts with empty data and nothing moves.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        _assertRunBlocked(exploit);
    }

    /// The same Exploit.run() on a pool that is 30 minutes old and has seen a
    /// swap: the result does not depend on the pool's age or history.
    function test_patched_exploitBlockedOnWarmPool() public {
        Exploit exploit = new Exploit();
        vm.warp(block.timestamp + 30 minutes);
        vm.roll(block.number + 1);
        _swapNativeForForeign(exploit, address(0xD057), 1e9);
        _assertRunBlocked(exploit);
    }

    /// Ordinary use of the pool still works: a second LP adds and removes
    /// balanced liquidity pro rata, and a router swap pays the calculateSwap
    /// amount. Nobody can mint synths any more.
    function test_patched_liquidityAndSwapsStillWork() public {
        Exploit exploit = new Exploit();
        VaderPoolV2 pool = exploit.pool();
        TestToken nativeAsset = exploit.nativeAsset();
        TestToken foreignAsset = exploit.foreignAsset();
        IERC20 foreign = IERC20(address(foreignAsset));

        // A trader swaps 10 native for foreign through the router.
        (uint112 rNative, uint112 rForeign, ) = pool.getReserves(foreign);
        uint256 expectedOut = VaderMath.calculateSwap(10 ether, rNative, rForeign);
        uint256 got = _swapNativeForForeign(exploit, address(0x7EAD), 10 ether);
        emit log_named_uint("swap: foreign out for 10 native", got);
        assertEq(got, expectedOut, "swap amount");
        assertGt(got, 9 ether, "swap paid too little");

        // A second LP adds 100 native at the current pool ratio and removes it.
        address lp2 = address(0x1D2);
        (rNative, rForeign, ) = pool.getReserves(foreign);
        uint256 foreignIn = (100 ether * uint256(rForeign)) / uint256(rNative);
        nativeAsset.mint(lp2, 100 ether);
        foreignAsset.mint(lp2, foreignIn);
        vm.startPrank(lp2);
        nativeAsset.approve(address(pool), type(uint256).max);
        foreignAsset.approve(address(pool), type(uint256).max);
        uint256 units = pool.mintFungible(foreign, 100 ether, foreignIn, lp2, lp2);
        IERC20(address(exploit.wrapper().tokens(foreign))).approve(address(pool), type(uint256).max);
        (uint256 outNative, uint256 outForeign) = pool.burnFungible(foreign, units, lp2);
        vm.stopPrank();
        emit log_named_uint("lp2 native back of 100", outNative);
        emit log_named_uint("lp2 foreign back", outForeign);
        assertApproxEqRel(outNative, 100 ether, 1e15, "lp2 native not returned pro rata");
        assertApproxEqRel(outForeign, foreignIn, 1e15, "lp2 foreign not returned pro rata");

        // The synth entry points are gone for every caller.
        address user = address(0xB0B);
        nativeAsset.mint(user, 100 ether);
        vm.startPrank(user);
        nativeAsset.approve(address(pool), type(uint256).max);
        vm.expectRevert(bytes(""));
        IVaderPoolV2Synths(address(pool)).mintSynth(foreign, 100 ether, user, user);
        vm.stopPrank();
        assertEq(address(exploit.factory().synths(foreign)), address(0), "synth created");
        assertEq(nativeAsset.balanceOf(user), 100 ether, "user native taken");
    }

    /// Not part of H-02 and not changed by this patch: the exploit's
    /// lopsided mintFungible / burnFungible plus the router rebalance, with no
    /// synth calls, nets the same amounts on the patched pool as on the
    /// original code (82.969 native, 5.972 foreign). The synth leg that this
    /// patch removes added the rest of the recorded profit (14.489 native,
    /// 1.712 foreign).
    function test_patched_lpOnlyPathIsOutsideThisFix() public {
        Exploit exploit = new Exploit();
        VaderPoolV2 pool = exploit.pool();
        TestToken nativeAsset = exploit.nativeAsset();
        TestToken foreignAsset = exploit.foreignAsset();
        IERC20 foreign = IERC20(address(foreignAsset));

        int256 nat0 = int256(nativeAsset.balanceOf(address(exploit)));
        int256 for0 = int256(foreignAsset.balanceOf(address(exploit)));
        vm.startPrank(address(exploit));
        uint256 lp = pool.mintFungible(foreign, 1 ether, 8_000 ether, address(exploit), address(exploit));
        IERC20(address(exploit.wrapper().tokens(foreign))).approve(address(pool), type(uint256).max);
        pool.burnFungible(foreign, lp, address(exploit));
        vm.stopPrank();
        _rebalance(exploit, for0);

        int256 netNative = int256(nativeAsset.balanceOf(address(exploit))) - nat0;
        int256 netForeign = int256(foreignAsset.balanceOf(address(exploit))) - for0;
        emit log_named_int("lp-only net native", netNative);
        emit log_named_int("lp-only net foreign", netForeign);
        assertEq(netNative, 82968607320437080767, "lp-only native differs from original code");
        assertEq(netForeign, 5972144000707329917, "lp-only foreign differs from original code");
    }

    function _assertRunBlocked(Exploit exploit) internal {
        VaderPoolV2 pool = exploit.pool();
        TestToken nativeAsset = exploit.nativeAsset();
        TestToken foreignAsset = exploit.foreignAsset();

        uint256 poolNativeBefore = nativeAsset.balanceOf(address(pool));
        uint256 poolForeignBefore = foreignAsset.balanceOf(address(pool));
        uint256 attackerNativeBefore = nativeAsset.balanceOf(address(exploit));
        uint256 attackerForeignBefore = foreignAsset.balanceOf(address(exploit));

        vm.expectRevert(bytes(""));
        exploit.run();

        emit log_named_uint("pool native after blocked run", nativeAsset.balanceOf(address(pool)));
        assertGe(poolNativeBefore, 1_000 ether, "setup pool native");
        assertEq(nativeAsset.balanceOf(address(pool)), poolNativeBefore, "pool native moved");
        assertEq(foreignAsset.balanceOf(address(pool)), poolForeignBefore, "pool foreign moved");
        assertEq(nativeAsset.balanceOf(address(exploit)), attackerNativeBefore, "attacker native moved");
        assertEq(foreignAsset.balanceOf(address(exploit)), attackerForeignBefore, "attacker foreign moved");
        assertEq(exploit.netNative(), 0, "exploit recorded native profit");
        assertEq(exploit.netForeign(), 0, "exploit recorded foreign profit");
        assertEq(address(exploit.factory().synths(IERC20(address(foreignAsset)))), address(0), "synth created");
    }

    function _swapNativeForForeign(Exploit exploit, address who, uint256 amount) internal returns (uint256 out) {
        TestToken nativeAsset = exploit.nativeAsset();
        TestToken foreignAsset = exploit.foreignAsset();
        nativeAsset.mint(who, amount);
        IERC20[] memory path = new IERC20[](2);
        path[0] = IERC20(address(nativeAsset));
        path[1] = IERC20(address(foreignAsset));
        uint256 before = foreignAsset.balanceOf(who);
        vm.startPrank(who);
        nativeAsset.approve(address(exploit.router()), type(uint256).max);
        exploit.router().swapExactTokensForTokens(amount, 0, path, who, block.timestamp + 1);
        vm.stopPrank();
        out = foreignAsset.balanceOf(who) - before;
    }

    // Step 5 of Exploit.run(), copied: buy back the foreign shortfall.
    function _rebalance(Exploit exploit, int256 for0) internal {
        TestToken nativeAsset = exploit.nativeAsset();
        TestToken foreignAsset = exploit.foreignAsset();
        IERC20[] memory path = new IERC20[](2);
        path[0] = IERC20(address(nativeAsset));
        path[1] = IERC20(address(foreignAsset));
        vm.startPrank(address(exploit));
        for (uint256 i = 0; i < 30; i++) {
            int256 nf = int256(foreignAsset.balanceOf(address(exploit))) - for0;
            if (nf >= 0) break;
            (, uint112 rF, ) = exploit.pool().getReserves(IERC20(address(foreignAsset)));
            uint256 want = uint256(-nf);
            if (want > uint256(rF) / 5) want = uint256(rF) / 5;
            if (want == 0) break;
            exploit.router().swapExactTokensForTokens(want, 0, path, address(exploit), block.timestamp + 1);
        }
        vm.stopPrank();
    }
}
