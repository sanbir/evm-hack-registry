// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): notifyChallengeSucceeded
// calls PositionV1's _restrictMinting(3 days) before withdrawing collateral.
// Everything else is the vulnerable file, including Exploit and the attack it runs.
import "../patch/src/test/20018-h-03-when-the-challenge-is-successful-the-user-can-send-toke.sol";

// Patch verification for finding 20018 (successful challenge + front-run top-up
// skips the cooldown). The control (the attack mints on the original code) is
// the PoC's own test, test/20018-h-03-when-the-challenge-is-successful-the-user-can-send-toke_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding20018PatchTest is Test {
    /// Same attack, patched position: end() pushes cooldown out by 3 days, so
    /// Exploit.run reverts on "still cooling" and no ZCHF is minted.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        Position position = exp.position();
        ZCHF zchf = exp.zchf();
        uint256 colBefore = position.collateralBalance();
        uint256 cooldownBefore = position.cooldown();

        vm.expectRevert(bytes("still cooling"));
        exp.run();

        // The run rolled back. The constructor's 1 WETH is still in the position,
        // and the owner holds none of the 1000 ZCHF the challenge was meant to block.
        assertEq(zchf.balanceOf(address(exp)), 0, "no ZCHF minted");
        assertEq(position.minted(), 0, "no debt");
        assertEq(position.collateralBalance(), colBefore, "collateral unchanged");
        assertEq(colBefore, 1e18, "original minimum still in the position");
        assertEq(position.cooldown(), cooldownBefore, "cooldown rolled back with the run");
        assertEq(exp.mintedAfterChallenge(), 0, "mintedAfterChallenge unset");
        console2.log("patched zchf balance", zchf.balanceOf(address(exp)));
        console2.log("patched position minted", position.minted());
        console2.log("patched position collateral", position.collateralBalance());
    }

    /// Honest mint works while cooldown has elapsed. A successful challenge that
    /// leaves minimum collateral cools minting for 3 days, then minting works.
    /// A challenge that drains below the minimum still sets cooldown to expiration.
    function test_patched_mintWorksAndChallengeCoolsForThreeDays() public {
        CollateralToken col = new CollateralToken();
        ZCHF zchf = new ZCHF();
        MintingHub hub = new MintingHub();

        Position open = new Position(address(this), address(hub), address(col), address(zchf), 1e18, 1000e18);
        col.mint(address(open), 1e18);
        open.mint(1000e18);
        assertEq(zchf.balanceOf(address(this)), 1000e18, "honest mint");
        assertEq(open.minted(), 1000e18, "honest debt");
        console2.log("honest minted", zchf.balanceOf(address(this)));

        Position closed = new Position(address(this), address(hub), address(col), address(zchf), 1e18, 1000e18);
        col.mint(address(closed), 1e18);
        hub.end(hub.launchChallenge(closed, 1e18));
        assertEq(closed.collateralBalance(), 0, "fully withdrawn");
        assertEq(closed.cooldown(), closed.expiration(), "close still extends to expiration");
        col.mint(address(closed), 1e18);
        vm.expectRevert(bytes("cooldown"));
        closed.mint(1000e18);
        console2.log("close cooldown", closed.cooldown());

        Position cooled = new Position(address(this), address(hub), address(col), address(zchf), 1e18, 1000e18);
        col.mint(address(cooled), 1e18);
        col.mint(address(this), 1e18);
        uint256 id = hub.launchChallenge(cooled, 1e18);
        col.approve(address(cooled), 1e18);
        cooled.donateCollateral(1e18);
        uint256 settledAt = block.timestamp;
        hub.end(id);

        assertEq(cooled.collateralBalance(), 1e18, "one unit remains");
        assertEq(cooled.cooldown(), settledAt + 3 days, "3 day cooldown");
        assertTrue(cooled.cooldown() != cooled.expiration(), "not the expiration close");
        vm.expectRevert(bytes("cooldown"));
        cooled.mint(1000e18);
        console2.log("challenge cooldown", cooled.cooldown());

        vm.warp(settledAt + 3 days);
        cooled.mint(1000e18);
        assertEq(cooled.minted(), 1000e18, "mint after 3 days");
        assertEq(zchf.balanceOf(address(this)), 2000e18, "second 1000 ZCHF");
        console2.log("minted after cooldown", cooled.minted());
    }
}
