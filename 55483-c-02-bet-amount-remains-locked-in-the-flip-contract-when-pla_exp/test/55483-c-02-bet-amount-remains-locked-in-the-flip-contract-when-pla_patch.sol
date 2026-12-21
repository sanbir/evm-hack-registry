// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched copy: on a win Flip forwards betAmount - managerFee to staking, the
// amount Pashov C-02 recommends. The Exploit and its run() checks are unchanged,
// including require(locked == 90 ether).
import "../patch/src/test/55483-c-02-bet-amount-remains-locked-in-the-flip-contract-when-pla.sol";

// Patch verification for finding 55483 (winning bet stays locked in Flip).
// The control is the PoC's own test,
// test/55483-c-02-bet-amount-remains-locked-in-the-flip-contract-when-pla_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55483PatchTest is Test {
    /// Same run, patched Flip: the win forwards the 100 bet, locked is 0, and
    /// run() reverts on require(locked == 90 ether). The revert rolls the
    /// transfers back, so Flip holds 0 and staking still holds 1000.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BetToken token = e.token();
        Flip flip = e.flip();
        StakingPool staking = e.staking();

        assertEq(token.balanceOf(address(e)), 200 ether, "player seeded");
        assertEq(token.balanceOf(address(staking)), 1000 ether, "staking seeded");
        assertEq(token.balanceOf(address(flip)), 0, "flip empty");

        vm.expectRevert(bytes("locked"));
        e.run();

        assertEq(token.balanceOf(address(flip)), 0, "flip holds nothing");
        assertEq(token.balanceOf(address(staking)), 1000 ether, "staking intact");
        assertEq(token.balanceOf(address(e)), 200 ether, "player still holds 200");
        assertEq(e.locked(), 0, "no recorded lock");
        assertEq(flip.lastLocked(), 0, "settlement rolled back");
        console2.log("patched run reverted; flip balance");
        console2.log(token.balanceOf(address(flip)));
        console2.log("staking balance");
        console2.log(token.balanceOf(address(staking)));
    }

    /// An honest win on the patched Flip pays 190, returns the 100 bet to
    /// staking, and leaves Flip empty. Staking ends at 910, the fair 90 loss.
    function test_patched_winForwardsFullBet() public {
        BetToken token = new BetToken();
        StakingPool staking = new StakingPool(token);
        address manager = address(0xA11CE);
        Flip flip = new Flip(token, staking, manager, false);
        staking.authorize(address(flip));
        token.mint(address(staking), 1000 ether);
        token.mint(address(this), 100 ether);

        token.approve(address(flip), 100 ether);
        flip.bet();
        assertEq(token.balanceOf(address(flip)), 100 ether, "bet held");
        assertEq(token.balanceOf(address(this)), 0, "player paid");

        uint256 locked = flip.resolveWin();
        assertEq(locked, 0, "nothing locked");
        assertEq(flip.lastLocked(), 0, "stored lock");
        assertEq(token.balanceOf(address(flip)), 0, "flip empty");
        assertEq(token.balanceOf(address(this)), 190 ether, "player payout");
        assertEq(token.balanceOf(address(staking)), 910 ether, "staking fair loss");
        assertEq(token.balanceOf(manager), 0, "manager share 0");
        console2.log("honest locked");
        console2.log(locked);
        console2.log("honest staking");
        console2.log(token.balanceOf(address(staking)));
        console2.log("honest player");
        console2.log(token.balanceOf(address(this)));
    }
}
