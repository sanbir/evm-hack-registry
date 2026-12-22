// SPDX-License-Identifier: MIT
pragma solidity =0.8.9;

import "forge-std/Test.sol";
// PATCHED copy of the PoC's contracts: mintSynth / burnSynth price from a
// 30-minute TWAP of the pair's priceCumulative values.
import "../patch/src/test/42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain.sol";

// Patch verification for finding 42333 (H-02). The control (the attack succeeds
// on the original code) is the PoC's own test,
// test/42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain_exp.sol.
//
// Run offline: forge test --offline -vv
contract VaderSynthOraclePatchTest is Test {
    uint32 constant TWAP_PERIOD = 30 minutes;

    TestToken nativeAsset;
    TestToken foreignAsset;
    VaderPoolV2 pool;
    SynthFactory factory;
    VaderRouterV2 router;

    /// Same recorded call, patched pool: mintSynth cannot price the same-block
    /// reserve move. A later timestamp with the moved reserves left in place
    /// still cannot mint from that spot.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        VaderPoolV2 xpool = exploit.pool();
        TestToken xnative = exploit.nativeAsset();
        TestToken xforeign = exploit.foreignAsset();

        uint256 poolNativeBefore = xnative.balanceOf(address(xpool));
        uint256 attackerNativeBefore = xnative.balanceOf(address(exploit));
        uint256 attackerForeignBefore = xforeign.balanceOf(address(exploit));

        vm.expectRevert(bytes("VaderPoolV2: Synth TWAP not ready"));
        exploit.run();

        assertEq(poolNativeBefore, 1_000 ether, "setup pool native");
        assertEq(xnative.balanceOf(address(xpool)), poolNativeBefore, "pool native moved");
        assertEq(xnative.balanceOf(address(exploit)), attackerNativeBefore, "attacker native moved");
        assertEq(xforeign.balanceOf(address(exploit)), attackerForeignBefore, "attacker foreign moved");
        assertEq(exploit.netNative(), 0, "exploit recorded native profit");
        assertEq(exploit.netForeign(), 0, "exploit recorded foreign profit");

        vm.prank(address(exploit));
        uint256 attackerLP = xpool.mintFungible(
            IERC20(address(xforeign)),
            1 ether,
            8_000 ether,
            address(exploit),
            address(exploit)
        );
        assertGt(attackerLP, 0, "lopsided lp");

        // Leave the moved reserves in place across later timestamps, still
        // inside the first TWAP window, and try to mint from that spot.
        vm.warp(block.timestamp + 10 minutes);
        vm.roll(block.number + 1);

        vm.prank(address(exploit));
        vm.expectRevert(bytes("VaderPoolV2: Synth TWAP not ready"));
        xpool.mintSynth(IERC20(address(xforeign)), 100 ether, address(exploit), address(exploit));

        assertEq(
            address(exploit.factory().synths(IERC20(address(xforeign)))),
            address(0),
            "delayed mint priced lopsided spot"
        );
        assertEq(xnative.balanceOf(address(xpool)), poolNativeBefore + 1 ether, "pool native after delayed mint");
    }

    /// The same four pool calls as the exploit (lopsided LP, mintSynth,
    /// burnFungible, burnSynth) in one block on a pool whose TWAP is warm. The
    /// synth leg prices from the pre-manipulation average, so the synths redeem
    /// for less native than was deposited.
    function test_patched_warmTwapIgnoresSameBlockReserveMove() public {
        _deployPool(1_000 ether);
        vm.warp(block.timestamp + TWAP_PERIOD);
        vm.roll(block.number + 1);
        _dustSwap(address(0xD057)); // closes the first window, stores its average

        address attacker = address(0xA77);
        nativeAsset.mint(attacker, 1_000 ether);
        foreignAsset.mint(attacker, 8_000 ether);
        vm.startPrank(attacker);
        nativeAsset.approve(address(pool), type(uint256).max);
        foreignAsset.approve(address(pool), type(uint256).max);

        uint256 attackerLP = pool.mintFungible(IERC20(address(foreignAsset)), 1 ether, 8_000 ether, attacker, attacker);
        uint256 minted = pool.mintSynth(IERC20(address(foreignAsset)), 100 ether, attacker, attacker);
        Synth synth = Synth(address(factory.synths(IERC20(address(foreignAsset)))));
        IERC20(address(LPWrapper(address(pool.wrapper())).tokens(IERC20(address(foreignAsset))))).approve(
            address(pool),
            type(uint256).max
        );
        pool.burnFungible(IERC20(address(foreignAsset)), attackerLP, attacker);
        uint256 nativeBeforeBurn = nativeAsset.balanceOf(attacker);
        IERC20(address(synth)).approve(address(pool), type(uint256).max);
        uint256 redeemed = pool.burnSynth(IERC20(address(foreignAsset)), minted, attacker);
        vm.stopPrank();

        emit log_named_uint("synths minted for 100 native", minted);
        emit log_named_uint("native redeemed after reserve move", redeemed);
        // At the 1:1 TWAP, 100 native mints fewer than 100 synths.
        assertLt(minted, 100 ether, "mint priced from moved spot");
        assertLt(redeemed, 100 ether, "synth round trip returned more native than deposited");
        assertEq(nativeAsset.balanceOf(attacker), nativeBeforeBurn + redeemed, "redeem transfer");
    }

    /// Ordinary use: once the pool is 30 minutes old, back-to-back synth
    /// operations in the same window work, and a dust swap sent just before a
    /// redemption does not block it.
    function test_patched_mintAndBurnSynthStillWork() public {
        _deployPool(1_000 ether);
        vm.warp(block.timestamp + TWAP_PERIOD);
        vm.roll(block.number + 1);

        (uint112 rNative, uint112 rForeign, ) = pool.getReserves(IERC20(address(foreignAsset)));
        uint256 expectedFirst = VaderMath.calculateSwap(100 ether, rNative, rForeign);

        address user = address(0xB0B);
        address user2 = address(0xCAFE);
        uint256 minted = _mintSynth(user, 100 ether);
        emit log_named_uint("first synth mint", minted);
        assertEq(minted, expectedFirst, "first mint not at the 1:1 average");

        // A second user one minute later, inside the new window.
        vm.warp(block.timestamp + 1 minutes);
        vm.roll(block.number + 1);
        uint256 minted2 = _mintSynth(user2, 50 ether);
        emit log_named_uint("second synth mint, 1 minute later", minted2);
        assertGt(minted2, 0, "second mint");
        assertLt(minted2, 50 ether, "second mint above the 1:1 average");

        // The first user redeems half in the same block.
        Synth synth = Synth(address(factory.synths(IERC20(address(foreignAsset)))));
        uint256 r1 = _burnSynth(user, minted / 2);
        emit log_named_uint("immediate redemption of half", r1);
        assertGt(r1, (minted / 2) * 8 / 10, "immediate redemption too small");
        assertLt(r1, minted / 2, "immediate redemption above the 1:1 average");

        // A dust swap right before each redemption, over five 30-minute windows.
        uint256 left = synth.balanceOf(user2);
        for (uint256 i = 0; i < 5; i++) {
            vm.warp(block.timestamp + TWAP_PERIOD);
            vm.roll(block.number + 1);
            _dustSwap(address(uint160(0xD000 + i)));
            uint256 r = _burnSynth(user2, left / 10);
            assertGt(r, 0, "redemption after dust swap");
        }
        emit log_named_uint("user2 synths left after 5 redemptions", synth.balanceOf(user2));

        uint256 rest = synth.balanceOf(user);
        uint256 r2 = _burnSynth(user, rest);
        emit log_named_uint("user redeems the rest", r2);
        assertEq(synth.balanceOf(user), 0, "synths burned");
        assertGt(nativeAsset.balanceOf(address(pool)), 0, "pool still holds native");
    }

    function _deployPool(uint256 seed) internal {
        nativeAsset = new TestToken("Vader", "VADER");
        foreignAsset = new TestToken("USD Coin", "USDC");
        pool = new VaderPoolV2(false, IERC20(address(nativeAsset)));
        factory = new SynthFactory(address(pool));
        LPWrapper wrapper = new LPWrapper(address(pool));
        router = new VaderRouterV2(IVaderPoolV2(address(pool)));
        pool.initialize(ILPWrapper(address(wrapper)), ISynthFactory(address(factory)), address(router));
        pool.setTokenSupport(IERC20(address(foreignAsset)), true);
        pool.setFungibleTokenSupport(IERC20(address(foreignAsset)));
        new LPProvider(pool, nativeAsset, foreignAsset, seed);
    }

    function _mintSynth(address who, uint256 amount) internal returns (uint256 minted) {
        nativeAsset.mint(who, amount);
        vm.startPrank(who);
        nativeAsset.approve(address(pool), type(uint256).max);
        minted = pool.mintSynth(IERC20(address(foreignAsset)), amount, who, who);
        vm.stopPrank();
    }

    function _burnSynth(address who, uint256 amount) internal returns (uint256 redeemed) {
        Synth synth = Synth(address(factory.synths(IERC20(address(foreignAsset)))));
        uint256 before = nativeAsset.balanceOf(who);
        vm.startPrank(who);
        IERC20(address(synth)).approve(address(pool), type(uint256).max);
        redeemed = pool.burnSynth(IERC20(address(foreignAsset)), amount, who);
        vm.stopPrank();
        assertEq(nativeAsset.balanceOf(who), before + redeemed, "native returned");
    }

    function _dustSwap(address who) internal {
        nativeAsset.mint(who, 1e9);
        IERC20[] memory path = new IERC20[](2);
        path[0] = IERC20(address(nativeAsset));
        path[1] = IERC20(address(foreignAsset));
        vm.startPrank(who);
        nativeAsset.approve(address(router), type(uint256).max);
        router.swapExactTokensForTokens(1e9, 0, path, who, block.timestamp + 1);
        vm.stopPrank();
    }
}
