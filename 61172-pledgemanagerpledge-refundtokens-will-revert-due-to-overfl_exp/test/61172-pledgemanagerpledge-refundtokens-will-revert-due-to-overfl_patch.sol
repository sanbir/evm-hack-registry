// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PledgeManager.pledge and
// PledgeManager.refundTokens widen one uint32 operand to uint256 before multiplying, as
// Cyfrin's recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import {
    Exploit,
    MiniToken,
    PledgeManager
} from "../patch/src/test/61172-pledgemanagerpledge-refundtokens-will-revert-due-to-overfl.sol";

// Patch verification for finding 61172 (PledgeManager uint32 * uint32 overflow).
// The control (the $5,000 pledge reverts on the original code) is the PoC's own test,
// test/61172-pledgemanagerpledge-refundtokens-will-revert-due-to-overfl_exp.sol.
//
// Run offline: forge test --offline -vv
contract PledgeOverflowPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant USER = 0x1111111111111111111111111111111111111111;

    /// Same run, patched PledgeManager: the $1 x 5000 pledge goes through and charges
    /// 5e9 units, so nothing is denied and no marker is minted to the DoS probe.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        // run() creates stablecoin, manager, marker in this order (Exploit nonces 1, 2, 3).
        MiniToken stablecoin = MiniToken(vm.computeCreateAddress(address(e), 1));
        PledgeManager manager = PledgeManager(vm.computeCreateAddress(address(e), 2));
        MiniToken marker = MiniToken(vm.computeCreateAddress(address(e), 3));

        assertFalse(e.pledgeReverted(), "the $5,000 pledge no longer reverts");
        assertEq(e.markerMinted(), 0, "nothing recorded as denied");
        assertEq(marker.balanceOf(SINK), 0, "DoS probe holds no marker");

        // The pledge was actually taken: 5e9 units moved from the user to the manager.
        assertEq(manager.pledgedOf(USER), 5_000_000_000, "pledge recorded");
        assertEq(stablecoin.balanceOf(address(manager)), 5_000_000_000, "stablecoin received");
        assertEq(stablecoin.balanceOf(USER), 0, "user paid the full 5e9");
        console2.log("patched pledge recorded");
        console2.log(manager.pledgedOf(USER));
    }

    /// The patched contract still prices pledges and refunds exactly: small amounts give
    /// the same results as before, and amounts above type(uint32).max no longer revert.
    function test_patched_pledgeAndRefundAboveUint32Max() public {
        MiniToken stablecoin = new MiniToken("USDC");
        PledgeManager manager = new PledgeManager(stablecoin);
        address user = address(0xBEEF);

        // A small pledge, which also worked on the original code: $2.50 x 100 = 250e6.
        stablecoin.mint(user, 250_000_000);
        assertEq(manager.pledge(user, 2_500_000, 100), 250_000_000, "small pledge");

        // The finding's chisel example: type(uint32).max x 10 = 42,949,672,950.
        uint256 big = uint256(type(uint32).max) * 10;
        stablecoin.mint(user, big);
        assertEq(manager.pledge(user, type(uint32).max, 10), big, "pledge above uint32 max");
        assertEq(manager.pledgedOf(user), big + 250_000_000, "both pledges recorded");
        assertEq(stablecoin.balanceOf(address(manager)), big + 250_000_000, "manager holds both");
        assertEq(stablecoin.balanceOf(user), 0, "user paid both");

        // Refund the large pledge: numTokens * pricePerToken is also above uint32 max.
        assertEq(manager.refundTokens(user, type(uint32).max, 10), big, "refund above uint32 max");
        assertEq(manager.pledgedOf(user), 250_000_000, "only the small pledge left");
        assertEq(stablecoin.balanceOf(user), big, "user got the large pledge back");

        // Refunding more than was pledged still reverts (checked subtraction).
        vm.expectRevert(stdError.arithmeticError);
        manager.refundTokens(user, 1_000_000, 251);
    }
}
