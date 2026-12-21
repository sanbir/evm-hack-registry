// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): a negative
// accFundingRate is paid in full by shorts and scaled by oiShort/oiLong onto
// longs, the accounting Ostium shipped in OstiumPairInfos.getPendingAccFundingFees.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import {
    Exploit,
    Funding,
    Token
} from "../patch/src/test/61508-h-01-undervalued-funding-fee-when-accfundingrate-is-negative.sol";

// Patch verification for finding 61508 (undervalued funding fee when accFundingRate is negative).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61508-h-01-undervalued-funding-fee-when-accfundingrate-is-negative_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61508PatchTest is Test {
    /// Same attack, patched Funding: longs are credited the full 400000, so the
    /// exploit's require(longGot == 100000) reverts and the short keeps nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token usdc = e.usdc();
        Funding funding = e.funding();
        address longTrader = e.LONG();

        vm.expectRevert(bytes("long credit"));
        e.run();

        assertEq(usdc.balanceOf(longTrader), 0, "long unpaid after revert");
        assertEq(usdc.balanceOf(address(e)), 0, "short kept nothing");
        assertEq(usdc.balanceOf(address(funding)), 400000 ether, "escrow intact");
    }

    /// Honest settle of the same negative rate: longs receive the full escrow
    /// and the short is not refunded a leftover.
    function test_patched_negativeRatePaysLongsInFull() public {
        Token usdc = new Token("USDC", "USDC", 18);
        Funding funding = new Funding(usdc);
        address longTrader = address(0x4444);
        funding.init(longTrader, address(this), 100 ether, 400 ether);
        usdc.mint(address(funding), 400000 ether);

        (uint256 longCredit, uint256 shortRefund) = funding.settle(-1000 ether);

        assertEq(longCredit, 400000 ether, "full funding");
        assertEq(shortRefund, 0, "no remainder");
        assertEq(usdc.balanceOf(longTrader), 400000 ether);
        assertEq(usdc.balanceOf(address(this)), 0, "short was not refunded");
        assertEq(usdc.balanceOf(address(funding)), 0);
    }
}
