// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Exploit.run records
// and pays msg.value instead of (msg.value / 1e18) * 1e18. Everything else is
// byte-for-byte the vulnerable file, including RaffleFixed and the PoC harness
// checks that still expect the truncated 2 / 2 ether / 0.5 ether values.
import "../patch/src/test/56646-not-the-whole-amount-of-reef-is-transferred-due-to-accuracy.sol";

// Patch verification for finding 56646 (raffle entry truncated by / 1e18).
// The control (the truncation happens on the original code) is the PoC's own test,
// test/56646-not-the-whole-amount-of-reef-is-transferred-due-to-accuracy_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56646PatchTest is Test {
    address internal constant SELLER = 0x3333333333333333333333333333333333333333;

    /// Same 2.5 REEF entry, patched run(): the full wei amount is recorded, so
    /// the harness check wholeReef == 2 reverts and no remainder stays behind.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        uint256 sellerBefore = SELLER.balance;

        vm.expectRevert(bytes("whole"));
        e.run{value: 2.5 ether}();

        assertEq(e.entered(), 0, "entered rolled back");
        assertEq(e.wholeReef(), 0, "wholeReef rolled back");
        assertEq(e.payout(), 0, "payout rolled back");
        assertEq(e.stuck(), 0, "stuck rolled back");
        assertEq(address(e).balance, 0, "marketplace holds nothing");
        assertEq(SELLER.balance, sellerBefore, "seller unpaid after the revert");
    }

    /// Honest settlement through the patched assignments: 2.5 REEF and a whole
    /// 1 REEF are recorded and paid in full. The PoC harness on Exploit.run()
    /// still demands the truncated values, so this helper repeats those patched
    /// lines without the demonstration checks. RaffleFixed, left unchanged in
    /// the patched file, still pays msg.value as well.
    function test_patched_fullValuePaysSeller() public {
        HonestPatchedSettlement honest = new HonestPatchedSettlement();
        uint256 sellerBefore = SELLER.balance;

        honest.run{value: 2.5 ether}();
        assertEq(honest.entered(), 2.5 ether, "entered 2.5");
        assertEq(honest.wholeReef(), 2.5 ether, "recorded full wei");
        assertEq(honest.payout(), 2.5 ether, "paid 2.5");
        assertEq(honest.stuck(), 0, "nothing stuck");
        assertEq(address(honest).balance, 0, "contract empty");
        assertEq(SELLER.balance - sellerBefore, 2.5 ether, "seller received 2.5");

        uint256 sellerAfterFrac = SELLER.balance;
        honest.run{value: 1 ether}();
        assertEq(honest.entered(), 1 ether, "entered 1");
        assertEq(honest.wholeReef(), 1 ether, "whole REEF recorded in wei");
        assertEq(honest.payout(), 1 ether, "paid 1");
        assertEq(honest.stuck(), 0, "whole REEF sticks nothing");
        assertEq(address(honest).balance, 0, "contract empty after whole entry");
        assertEq(SELLER.balance - sellerAfterFrac, 1 ether, "seller received 1");

        RaffleFixed raffle = new RaffleFixed(SELLER);
        uint256 sellerAfterHonest = SELLER.balance;
        raffle.run{value: 2.5 ether}();
        assertEq(raffle.payout(), 2.5 ether, "control still pays 2.5");
        assertEq(raffle.stuck(), 0, "control sticks nothing");
        assertEq(address(raffle).balance, 0, "control empty");
        assertEq(SELLER.balance - sellerAfterHonest, 2.5 ether, "control seller received 2.5");
    }
}

/// Same settlement lines as the patched Exploit.run(), without the PoC harness
/// that still asserts the truncated 2 / 2 ether / 0.5 ether results.
contract HonestPatchedSettlement {
    address public constant SELLER = 0x3333333333333333333333333333333333333333;

    uint256 public entered;
    uint256 public wholeReef;
    uint256 public payout;
    uint256 public stuck;

    function run() external payable {
        entered = msg.value;
        wholeReef = msg.value;
        payout = wholeReef;
        stuck = entered - payout;
        (bool ok,) = payable(SELLER).call{value: payout}("");
        require(ok, "pay seller");
    }
}
