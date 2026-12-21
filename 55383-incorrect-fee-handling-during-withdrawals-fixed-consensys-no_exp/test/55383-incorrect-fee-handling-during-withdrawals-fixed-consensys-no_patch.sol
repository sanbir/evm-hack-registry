// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched copy: withdraw converts the full USDi amount into backing, then
// prices getFee on that backing amount. The Exploit and its run() checks are
// unchanged, including require(userOut == 190 ether).
import "../patch/src/test/55383-incorrect-fee-handling-during-withdrawals-fixed-consensys-no.sol";

// Patch verification for finding 55383 (withdraw fee taken in the wrong unit).
// The control is the PoC's own test,
// test/55383-incorrect-fee-handling-during-withdrawals-fixed-consensys-no_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55383PatchTest is Test {
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Backing backing = e.backing();
        USDiCoin coin = e.coin();
        USDiCoin fixedCoin = e.fixedCoin();
        address treasury = e.treasury();

        assertEq(backing.balanceOf(address(coin)), 200 ether, "coin seeded");
        assertEq(coin.balanceOf(address(e)), 100 ether, "usdi seeded");

        vm.expectRevert(bytes("overpaid"));
        e.run();

        assertEq(backing.balanceOf(treasury), 0, "treasury unchanged");
        assertEq(backing.balanceOf(address(e)), 0, "withdrawer kept nothing");
        assertEq(backing.balanceOf(address(coin)), 200 ether, "coin backing");
        assertEq(backing.balanceOf(address(fixedCoin)), 200 ether, "control coin backing");
        assertEq(coin.balanceOf(address(e)), 100 ether, "usdi still held");
        assertEq(fixedCoin.balanceOf(address(e)), 100 ether, "control usdi");
        assertEq(e.userOut(), 0, "no recorded payout");
        assertEq(e.feePaid(), 0, "no recorded fee");
        console2.log("patched run reverted; coin backing still");
        console2.log(backing.balanceOf(address(coin)));
    }

    /// Honest withdraw on the patched path pays 10% of the backing amount.
    /// 100 USDi at 2 backing per USDi is 200 backing: user 180, treasury 20.
    /// The pre-existing feeAfterConvert path pays the same amounts.
    function test_patched_withdrawPaysFeeInBacking() public {
        address treasury = address(0xA11CE);
        Backing backing = new Backing();
        USDiCoin coin = new USDiCoin(backing, treasury, false);
        backing.mint(address(coin), 200 ether);
        coin.mintUsdi(address(this), 100 ether);

        (uint256 userOut, uint256 feePaid) = coin.withdraw(100 ether);
        assertEq(userOut, 180 ether, "user");
        assertEq(feePaid, 20 ether, "fee");
        assertEq(backing.balanceOf(address(this)), 180 ether, "user balance");
        assertEq(backing.balanceOf(treasury), 20 ether, "treasury");
        assertEq(backing.balanceOf(address(coin)), 0, "coin emptied");
        assertEq(coin.balanceOf(address(this)), 0, "usdi burned");
        assertEq(coin.convertedNet(), 180 ether, "net backing");
        console2.log("honest userOut");
        console2.log(userOut);
        console2.log("honest feePaid");
        console2.log(feePaid);

        Backing backing2 = new Backing();
        USDiCoin fixedCoin = new USDiCoin(backing2, treasury, true);
        backing2.mint(address(fixedCoin), 200 ether);
        fixedCoin.mintUsdi(address(this), 100 ether);
        (uint256 fairOut, uint256 fairFee) = fixedCoin.withdraw(100 ether);
        assertEq(fairOut, 180 ether, "flag path user");
        assertEq(fairFee, 20 ether, "flag path fee");
        assertEq(backing2.balanceOf(treasury), 20 ether, "flag path treasury");
        assertEq(backing2.balanceOf(address(fixedCoin)), 0, "flag path coin");

        Backing backing3 = new Backing();
        USDiCoin half = new USDiCoin(backing3, treasury, false);
        backing3.mint(address(half), 100 ether);
        half.mintUsdi(address(this), 50 ether);
        (uint256 halfOut, uint256 halfFee) = half.withdraw(50 ether);
        assertEq(halfOut, 90 ether, "half user");
        assertEq(halfFee, 10 ether, "half fee");
        assertEq(half.balanceOf(address(this)), 0, "half burned");
        assertEq(backing3.balanceOf(address(half)), 0, "half coin");

        USDiCoin again = new USDiCoin(new Backing(), treasury, false);
        again.mintUsdi(address(this), 1 ether);
        vm.expectRevert(bytes("Amount must be greater than 0"));
        again.withdraw(0);
        vm.expectRevert(bytes("Insufficient balance"));
        again.withdraw(2 ether);
    }
}
