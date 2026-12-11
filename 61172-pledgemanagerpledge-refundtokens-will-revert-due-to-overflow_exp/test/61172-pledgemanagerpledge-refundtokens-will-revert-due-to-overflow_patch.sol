// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PledgeManager.pledge and
// PledgeManager.refundTokens cast one uint32 operand to uint256 before multiplying, as the
// Cyfrin recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/61172-pledgemanagerpledge-refundtokens-will-revert-due-to-overflow.sol";

// Patch verification for finding 61172 (uint32 * uint32 overflow in pledge / refundTokens).
// The control (the $5,000 pledge and its refund revert on the original code) is the PoC's
// own test, test/61172-pledgemanagerpledge-refundtokens-will-revert-due-to-overflow_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61172PatchTest is Test {
    uint32 internal constant PRICE = 1_000_000; // $1 at 6 decimals
    uint32 internal constant LARGE = 5000;

    /// Same run, patched manager: the 5,000-token pledge and its refund both go through, so
    /// the run's own check that the large pledge reverted fails and the run is rolled back.
    /// The denial the PoC demonstrates no longer happens: the same manager custodies 5e9.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken stable = e.stable();
        PledgeManager manager = e.manager();

        vm.expectRevert(bytes("large pledge must revert"));
        e.run();

        // Rolled back: no flags set, nothing pledged, the exploit still holds its 5,004 USDC.
        assertFalse(e.largeReverted(), "no large-pledge revert recorded");
        assertFalse(e.refundReverted(), "no refund revert recorded");
        assertEq(stable.balanceOf(address(e)), 5_004_000_000, "balance untouched by the rolled-back run");
        assertEq(manager.pledgedOf(address(e)), 0, "nothing pledged");

        // The harm is gone: a $5,000 pledge on this same manager is accepted in full...
        address user = address(0xBEEF);
        stable.mint(user, 5_000_000_000);
        vm.prank(user);
        stable.approve(address(manager), type(uint256).max);
        uint256 got = manager.pledge(user, PRICE, LARGE);
        assertEq(got, 5_000_000_000, "5000 USDC pledged");
        assertGt(got, uint256(type(uint32).max), "above the old uint32 cap");
        assertEq(stable.balanceOf(address(manager)), 5_000_000_000, "manager custodies 5000 USDC");
        assertEq(manager.pledgedOf(user), 5_000_000_000, "pledge recorded");

        // ...and the matching refund is booked and paid back.
        uint256 refunded = manager.refundTokens(user, PRICE, LARGE);
        assertEq(refunded, 5_000_000_000, "5000 USDC refunded");
        assertEq(stable.balanceOf(user), 5_000_000_000, "user has the 5000 USDC back");
        assertEq(manager.pledgedOf(user), 0, "pledge cleared");
        console2.log("patched pledge / refund of 5000 tokens at $1");
        console2.log(got);
    }

    /// The patched manager still prices pledges and refunds exactly: small pledges are
    /// unchanged, amounts add up, and the extremes (max uint32 times max uint32) fit.
    function test_patched_pledgeAndRefundAmountsExact() public {
        MiniToken stable = new MiniToken("USDC");
        PledgeManager manager = new PledgeManager(stable);
        address user = address(0xCAFE);
        uint256 maxProduct = uint256(type(uint32).max) * uint256(type(uint32).max);
        stable.mint(user, 4_000_000 + 5_000_000_000 + maxProduct);
        vm.prank(user);
        stable.approve(address(manager), type(uint256).max);

        // Small pledge: the same 4e6 the vulnerable code computed.
        assertEq(manager.pledge(user, PRICE, 4), 4_000_000, "4 tokens at $1");
        // Large pledge, then the extreme product.
        assertEq(manager.pledge(user, PRICE, LARGE), 5_000_000_000, "5000 tokens at $1");
        assertEq(
            manager.pledge(user, type(uint32).max, type(uint32).max), maxProduct, "uint32 max * uint32 max fits"
        );
        assertEq(manager.pledgedOf(user), 4_000_000 + 5_000_000_000 + maxProduct, "pledges add up");
        assertEq(stable.balanceOf(user), 0, "all custodied");

        // Partial refund of the 5000-token pledge: 2500 tokens = 2.5e9.
        assertEq(manager.refundTokens(user, PRICE, 2500), 2_500_000_000, "2500 tokens refunded");
        assertEq(stable.balanceOf(user), 2_500_000_000, "user got 2500 USDC back");
        assertEq(manager.pledgedOf(user), 4_000_000 + 2_500_000_000 + maxProduct, "pledge reduced");

        // A refund for an address that pledged nothing still fails (pledgedOf underflows).
        vm.expectRevert(stdError.arithmeticError);
        manager.refundTokens(address(0xD00D), PRICE, 1);
    }
}
