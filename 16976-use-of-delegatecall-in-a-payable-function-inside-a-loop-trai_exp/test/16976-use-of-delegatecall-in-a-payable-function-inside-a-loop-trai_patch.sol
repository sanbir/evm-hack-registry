// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Ladle.credit() credits the ETH
// that actually reached the Ladle's balance since the last credit, instead of msg.value
// (the pattern Yield's own Ladle uses in joinEther: it reads address(this).balance).
// batch() is unchanged. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/16976-use-of-delegatecall-in-a-payable-function-inside-a-loop-trai.sol";

// Patch verification for finding 16976 (payable delegatecall loop reuses msg.value).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/16976-use-of-delegatecall-in-a-payable-function-inside-a-loop-trai_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding16976PatchTest is Test {
    receive() external payable {}

    function _twoCredits() internal pure returns (bytes[] memory calls) {
        calls = new bytes[](2);
        calls[0] = abi.encodeWithSignature("credit()");
        calls[1] = abi.encodeWithSignature("credit()");
    }

    /// Same attack, patched Ladle: the second delegated credit() finds no new ETH, so the
    /// Ladle credits 1 ether for 1 ether supplied and the exploit's check that it was
    /// credited twice reverts.
    function test_patched_exploitBlocked() public {
        vm.deal(address(this), 1 ether);
        Exploit e = new Exploit();

        vm.expectRevert(bytes("msg.value not retained"));
        e.run{value: 1 ether}();

        // The run was rolled back: the caller keeps its ether, nothing is stuck anywhere.
        assertEq(address(this).balance, 1 ether, "ether returned with the revert");
        assertEq(address(e).balance, 0, "exploit holds nothing");

        // The exploit's batch, replayed on a patched Ladle: 1 ether in, 1 ether credited.
        Ladle ladle = new Ladle();
        ladle.batch{value: 1 ether}(_twoCredits());
        assertEq(ladle.credited(), 1 ether, "one payment counted once, not twice");
        assertEq(address(ladle).balance, 1 ether, "credited == ETH actually held");
        console2.log("patched credited (wei) for 1 ether in a [credit, credit] batch");
        console2.log(ladle.credited());
    }

    /// Honest flows still work: a direct payable credit, a batched credit carrying ETH,
    /// successive deposits, and a credit after the Ladle was emptied by withdraw().
    function test_patched_creditCountsEachPaymentOnce() public {
        vm.deal(address(this), 10 ether);
        Ladle ladle = new Ladle();

        ladle.credit{value: 1 ether}();
        assertEq(ladle.credited(), 1 ether, "direct credit");

        bytes[] memory one = new bytes[](1);
        one[0] = abi.encodeWithSignature("credit()");
        ladle.batch{value: 2 ether}(one);
        assertEq(ladle.credited(), 3 ether, "batched credit with ETH");

        ladle.credit(); // no ETH sent: nothing new to credit
        assertEq(ladle.credited(), 3 ether, "zero-value credit adds nothing");
        assertEq(address(ladle).balance, 3 ether, "balance matches credits");

        ladle.withdraw(payable(address(this)));
        assertEq(address(ladle).balance, 0, "withdrawn");
        assertEq(address(this).balance, 10 ether, "all ether back");

        ladle.credit{value: 0.5 ether}();
        assertEq(ladle.credited(), 3.5 ether, "credit after withdraw counts the new 0.5 ether");
    }
}
