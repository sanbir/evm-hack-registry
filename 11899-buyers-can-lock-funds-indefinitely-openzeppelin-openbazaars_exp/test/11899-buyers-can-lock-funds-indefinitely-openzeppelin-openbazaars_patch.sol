// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Escrow.addTokensToTransaction
// no longer writes lastModified, the fix OpenBazaar shipped in PR #9 (commit 452a206).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the run.
import "../patch/src/test/11899-buyers-can-lock-funds-indefinitely-openzeppelin-openbazaars.sol";

// Patch verification for finding 11899 (buyer top-up resets the escrow timeout).
// The control (the funds stay locked on the original code) is the PoC's own test,
// test/11899-buyers-can-lock-funds-indefinitely-openzeppelin-openbazaars_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding11899PatchTest is Test {
    uint256 internal constant N = 1000 ether;
    uint256 internal constant DUST = 1;

    /// Same run, patched escrow: the 1 wei top-up leaves lastModified at 0, the seller's
    /// release of the attack trade succeeds, and the exploit's check that it stayed locked
    /// reverts. Replaying the same steps then pays the seller for both trades.
    function test_patched_exploitBlocked() public {
        vm.warp(7200);
        Exploit e = new Exploit();
        Cash token = e.token();
        Escrow escrow = e.escrow();
        Buyer buyer = e.buyer();
        Seller seller = e.seller();

        vm.expectRevert(bytes("attack released"));
        e.run();

        // The run was rolled back as a whole.
        assertEq(token.balanceOf(address(escrow)), 0, "escrow empty after revert");
        assertEq(token.balanceOf(address(buyer)), 2 * N + DUST, "buyer funds back");

        // The same steps, one by one, against the patched escrow.
        bytes32 controlId = e.CONTROL_ID();
        bytes32 attackId = e.ATTACK_ID();
        buyer.approve(address(token), address(escrow), 2 * N + DUST);
        escrow.addTransaction(controlId, address(buyer), address(seller), N);
        seller.release(address(escrow), controlId);
        assertEq(token.balanceOf(address(seller)), N, "control released");

        escrow.addTransaction(attackId, address(buyer), address(seller), N);
        buyer.topUp(address(escrow), attackId, DUST);
        (uint256 value, uint256 lastModified,,,) = escrow.transactions(attackId);
        assertEq(value, N + DUST, "top-up counted");
        assertEq(lastModified, 0, "top-up did not reset the clock");
        assertTrue(escrow.isTimeLockExpired(escrow.TIMEOUT_HOURS(), lastModified), "timeout still expired");

        // The seller's timeout release now goes through: nothing stays locked.
        seller.release(address(escrow), attackId);
        assertEq(token.balanceOf(address(seller)), 2 * N + DUST, "seller paid for both trades");
        assertEq(token.balanceOf(address(escrow)), 0, "nothing locked in escrow");
        (,, uint8 status,,) = escrow.transactions(attackId);
        assertEq(status, escrow.STATUS_RELEASED(), "attack trade released");

        console2.log("seller received");
        console2.log(token.balanceOf(address(seller)));
        console2.log("left in escrow");
        console2.log(token.balanceOf(address(escrow)));
    }

    /// The buyer can still top up a funded trade (value grows, only the buyer may do it),
    /// and the seller timeout is still enforced, measured from the original fund time.
    function test_patched_topUpAddsValueAndTimeoutStillHolds() public {
        Cash token = new Cash();
        Escrow escrow = new Escrow(address(token));
        Buyer buyer = new Buyer();
        Seller seller = new Seller();
        token.mint(address(buyer), N + 5 ether);
        buyer.approve(address(token), address(escrow), N + 5 ether);

        bytes32 id = bytes32(uint256(7));
        escrow.addTransaction(id, address(buyer), address(seller), N);

        // Exactly 1 hour since lastModified (0): not yet expired, the seller cannot release.
        vm.warp(3600);
        vm.expectRevert(bytes("sigV.length is under the threshold."));
        seller.release(address(escrow), id);

        // Only the buyer can top up, and the top-up is added to the trade's value.
        vm.expectRevert(bytes("buyer"));
        escrow.addTokensToTransaction(id, 1 ether);
        buyer.topUp(address(escrow), id, 5 ether);
        (uint256 value, uint256 lastModified,,,) = escrow.transactions(id);
        assertEq(value, N + 5 ether, "value includes top-up");
        assertEq(lastModified, 0, "clock unchanged");
        assertEq(token.balanceOf(address(escrow)), N + 5 ether, "escrow holds both");

        // One second later the timeout has passed; the seller receives the full value.
        vm.warp(3601);
        seller.release(address(escrow), id);
        assertEq(token.balanceOf(address(seller)), N + 5 ether, "seller paid in full");
        assertEq(token.balanceOf(address(escrow)), 0, "escrow empty");

        // A released trade cannot be topped up or released again.
        vm.expectRevert(bytes("funded"));
        buyer.topUp(address(escrow), id, 1);
        vm.expectRevert(bytes("funded"));
        seller.release(address(escrow), id);
    }
}
