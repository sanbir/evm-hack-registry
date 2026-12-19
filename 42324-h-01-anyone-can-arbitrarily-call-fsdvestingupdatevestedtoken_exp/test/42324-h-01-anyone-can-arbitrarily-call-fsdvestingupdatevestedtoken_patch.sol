// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FSDVesting.updateVestedTokens
// requires msg.sender == fsd, the onlyFSD restriction Code4rena H-01 recommended.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and
// the attack it runs.
import "../patch/src/test/42324-h-01-anyone-can-arbitrarily-call-fsdvestingupdatevestedtoken.sol";

// Patch verification for finding 42324 (anyone can inflate FSDVesting.amount).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/42324-h-01-anyone-can-arbitrarily-call-fsdvestingupdatevestedtoken_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding42324PatchTest is Test {
    /// Same attack, patched vest: the stranger's update reverts, amount stays 100,
    /// and the vest keeps its 100 tokens.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        VestToken token = e.token();
        FSDVesting vest = e.vest();

        assertEq(vest.amount(), 100, "setup: amount 100");
        assertEq(token.balanceOf(address(vest)), 100, "setup: vest holds 100");
        assertEq(vest.calculateVestingClaim(), 5, "setup: fair cliff claim is 5");

        vm.expectRevert(bytes("FSDVesting::updateVestedTokens: Only FSD can update the vested amount"));
        e.run();

        assertEq(vest.amount(), 100, "amount not inflated");
        assertEq(token.balanceOf(address(vest)), 100, "vest still holds 100");
        assertEq(token.balanceOf(address(e)), 0, "beneficiary received nothing");
        assertEq(vest.claimed(), 0, "nothing claimed");

        console2.log("amount", vest.amount());
        console2.log("vest balance", token.balanceOf(address(vest)));
        console2.log("beneficiary balance", token.balanceOf(address(e)));
    }

    /// FSD can still raise amount, a non-FSD caller cannot, and an honest cliff
    /// claim still pays 5 and leaves 95 locked.
    function test_patched_fsdUpdateAndCliffClaimStillWork() public {
        VestToken token = new VestToken();
        FSDVesting vest = new FSDVesting(address(this), address(0xF5D), token);
        token.mint(address(vest), 100);

        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("FSDVesting::updateVestedTokens: Only FSD can update the vested amount"));
        vest.updateVestedTokens(address(this), 1900);
        assertEq(vest.amount(), 100, "stranger did not inflate");

        token.mint(address(vest), 50);
        vm.prank(address(0xF5D));
        vest.updateVestedTokens(address(this), 50);
        assertEq(vest.amount(), 150, "FSD raised amount");

        // Reset to the original 100-token vest for the honest cliff claim.
        VestToken token2 = new VestToken();
        FSDVesting vest2 = new FSDVesting(address(this), address(0xF5D), token2);
        token2.mint(address(vest2), 100);
        assertEq(vest2.calculateVestingClaim(), 5, "fair");
        uint256 paid = vest2.claimVestedTokens();
        assertEq(paid, 5, "paid 5");
        assertEq(token2.balanceOf(address(this)), 5, "beneficiary");
        assertEq(token2.balanceOf(address(vest2)), 95, "still locked");

        console2.log("fsd amount", vest.amount());
        console2.log("honest claim", paid);
    }
}
