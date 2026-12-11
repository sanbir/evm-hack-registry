// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeePayer.handleMintFee
// reverts when the ETH call() to the fee receiver fails, as Zokyo
// recommended and Onemind resolved. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/57634-eth-can-get-stuck-on-the-contract-zokyo-none-onemind-markdow.sol";

/// A fee receiver that accepts ETH, for the honest-mint flow.
contract AcceptEth {
    receive() external payable {}
}

// Patch verification for finding 57634 (FeePayer.handleMintFee ignores the call() result).
// The control (the fee gets stuck on the original code) is the PoC's own test,
// test/57634-eth-can-get-stuck-on-the-contract-zokyo-none-onemind-markdow_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57634PatchTest is Test {
    /// Same run, patched FeePayer: the rejected fee transfer reverts handleMintFee, so the
    /// mint is rolled back and the 1 ETH goes back to the caller instead of staying on FeePayer.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FeePayer payer = e.feePayer();
        RejectEth rejecter = e.rejecter();
        uint256 callerBefore = address(this).balance;

        vm.expectRevert(bytes("fee transfer"));
        e.run{value: 1 ether}();

        assertEq(address(payer).balance, 0, "no ETH stuck on FeePayer");
        assertEq(payer.mintCount(), 0, "mint rolled back");
        assertEq(payer.stuckRecorded(), 0, "nothing recorded as stuck");
        assertEq(address(rejecter).balance, 0, "receiver got nothing");
        assertEq(address(e).balance, 0, "exploit holds nothing");
        assertEq(address(this).balance, callerBefore, "caller keeps the 1 ETH");
        console2.log("patched FeePayer balance", address(payer).balance);
        console2.log("patched mintCount", payer.mintCount());
    }

    /// The patched FeePayer still works for a receiver that accepts ETH: each mint forwards
    /// the whole fee and counts once, and nothing stays on FeePayer.
    function test_patched_feeForwardedAndMintCounted() public {
        AcceptEth receiver = new AcceptEth();
        FeePayer payer = new FeePayer(RejectEth(payable(address(receiver))));

        payer.handleMintFee{value: 1 ether}();
        payer.handleMintFee{value: 0.5 ether}();
        payer.handleMintFee(); // zero-fee mint

        assertEq(address(receiver).balance, 1.5 ether, "receiver got every fee");
        assertEq(address(payer).balance, 0, "nothing stuck");
        assertEq(payer.mintCount(), 3, "three mints counted");
        assertEq(payer.stuckRecorded(), 0, "nothing recorded as stuck");
        console2.log("receiver balance", address(receiver).balance);
        console2.log("mintCount", payer.mintCount());
    }
}
