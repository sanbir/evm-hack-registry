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

    /// Same recorded call, patched pool: mintSynth cannot price the same-block
    /// reserve move. A later timestamp with the moved reserves left in place
    /// still cannot mint from that spot.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        VaderPoolV2 pool = exploit.pool();
        TestToken nativeAsset = exploit.nativeAsset();
        TestToken foreignAsset = exploit.foreignAsset();

        uint256 poolNativeBefore = nativeAsset.balanceOf(address(pool));
        uint256 attackerNativeBefore = nativeAsset.balanceOf(address(exploit));
        uint256 attackerForeignBefore = foreignAsset.balanceOf(address(exploit));

        vm.expectRevert(bytes("VaderPoolV2: Synth TWAP not ready"));
        exploit.run();

        assertEq(poolNativeBefore, 1_000 ether, "setup pool native");
        assertEq(nativeAsset.balanceOf(address(pool)), poolNativeBefore, "pool native moved");
        assertEq(nativeAsset.balanceOf(address(exploit)), attackerNativeBefore, "attacker native moved");
        assertEq(foreignAsset.balanceOf(address(exploit)), attackerForeignBefore, "attacker foreign moved");
        assertEq(exploit.netNative(), 0, "exploit recorded native profit");
        assertEq(exploit.netForeign(), 0, "exploit recorded foreign profit");

        vm.prank(address(exploit));
        uint256 attackerLP = pool.mintFungible(
            IERC20(address(foreignAsset)),
            1 ether,
            8_000 ether,
            address(exploit),
            address(exploit)
        );
        assertGt(attackerLP, 0, "lopsided lp");

        // Leave the moved reserves in place across later timestamps, still
        // inside the TWAP window, and try to mint from that spot.
        vm.warp(block.timestamp + 10 minutes);
        vm.roll(block.number + 1);

        vm.prank(address(exploit));
        vm.expectRevert(bytes("VaderPoolV2: Synth TWAP not ready"));
        pool.mintSynth(
            IERC20(address(foreignAsset)),
            100 ether,
            address(exploit),
            address(exploit)
        );

        assertEq(
            address(exploit.factory().synths(IERC20(address(foreignAsset)))),
            address(0),
            "delayed mint priced lopsided spot"
        );
        assertEq(
            nativeAsset.balanceOf(address(pool)),
            poolNativeBefore + 1 ether,
            "pool native after delayed mint"
        );
        assertEq(exploit.netNative(), 0, "delayed path recorded native profit");
        assertEq(exploit.netForeign(), 0, "delayed path recorded foreign profit");
        assertLt(
            nativeAsset.balanceOf(address(pool)),
            poolNativeBefore + 2 ether,
            "unexpected pool native"
        );
        assertGt(nativeAsset.balanceOf(address(pool)), 902.55 ether, "pool native drained");
    }

    /// After the TWAP window, an honest user can mint synths and, after another
    /// window, redeem them for native.
    function test_patched_mintAndBurnSynthStillWork() public {
        TestToken nativeAsset = new TestToken("Vader", "VADER");
        TestToken foreignAsset = new TestToken("USD Coin", "USDC");
        VaderPoolV2 pool = new VaderPoolV2(false, IERC20(address(nativeAsset)));
        SynthFactory factory = new SynthFactory(address(pool));
        LPWrapper wrapper = new LPWrapper(address(pool));
        VaderRouterV2 router = new VaderRouterV2(IVaderPoolV2(address(pool)));
        pool.initialize(ILPWrapper(address(wrapper)), ISynthFactory(address(factory)), address(router));
        pool.setTokenSupport(IERC20(address(foreignAsset)), true);
        pool.setFungibleTokenSupport(IERC20(address(foreignAsset)));

        address lp = address(0x5EED);
        nativeAsset.mint(lp, 1_000 ether);
        foreignAsset.mint(lp, 1_000 ether);
        vm.startPrank(lp);
        nativeAsset.approve(address(pool), type(uint256).max);
        foreignAsset.approve(address(pool), type(uint256).max);
        uint256 lpUnits = pool.mintFungible(IERC20(address(foreignAsset)), 1_000 ether, 1_000 ether, lp, lp);
        vm.stopPrank();
        assertGt(lpUnits, 0, "lp minted");

        vm.warp(block.timestamp + TWAP_PERIOD);
        vm.roll(block.number + 1);

        address user = address(0xB0B);
        nativeAsset.mint(user, 100 ether);
        vm.startPrank(user);
        nativeAsset.approve(address(pool), type(uint256).max);
        uint256 minted = pool.mintSynth(IERC20(address(foreignAsset)), 100 ether, user, user);
        vm.stopPrank();

        emit log_named_uint("honest synth minted", minted);
        assertGt(minted, 0, "no synths minted");
        Synth synth = Synth(address(factory.synths(IERC20(address(foreignAsset)))));
        assertEq(synth.balanceOf(user), minted, "synth balance");

        vm.warp(block.timestamp + TWAP_PERIOD);
        vm.roll(block.number + 1);

        uint256 nativeBeforeBurn = nativeAsset.balanceOf(user);
        vm.startPrank(user);
        IERC20(address(synth)).approve(address(pool), type(uint256).max);
        uint256 redeemed = pool.burnSynth(IERC20(address(foreignAsset)), minted, user);
        vm.stopPrank();

        emit log_named_uint("honest native redeemed", redeemed);
        assertGt(redeemed, 0, "no native redeemed");
        assertEq(nativeAsset.balanceOf(user), nativeBeforeBurn + redeemed, "native returned");
        assertEq(synth.balanceOf(user), 0, "synths burned");
        assertGt(nativeAsset.balanceOf(address(pool)), 0, "pool still holds native");
        assertGt(foreignAsset.balanceOf(address(pool)), 0, "pool still holds foreign");
        assertGt(lpUnits, 0, "seed lp still outstanding");
    }
}
