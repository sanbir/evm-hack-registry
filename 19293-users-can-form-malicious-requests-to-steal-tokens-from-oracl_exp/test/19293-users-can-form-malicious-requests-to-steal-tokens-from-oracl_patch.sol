// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Oracle.request reverts
// when the callback address is the LINK token, the checkCallbackAddress check
// Chainlink shipped for Sigma Prime LNK-01. The Exploit and its calls are unchanged.
import "../patch/src/test/19293-users-can-form-malicious-requests-to-steal-tokens-from-oracl.sol";

/// A consumer the oracle may still call. onData matches the two words fulfill passes.
contract HonestConsumer {
    address public beneficiary;
    uint256 public value;

    function onData(address who, uint256 data) external {
        beneficiary = who;
        value = data;
    }
}

// Patch verification for finding 19293 (a crafted request makes fulfill transfer
// the oracle's LINK). The control (the attack succeeds on the original code) is
// the PoC's own test, test/19293-users-can-form-malicious-requests-to-steal-tokens-from-oracl_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding19293PatchTest is Test {
    /// Same attack, patched oracle: request reverts before the callback is stored,
    /// so fulfill never runs and the oracle's LINK does not move.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LinkToken link = e.link();
        Oracle oracle = e.oracle();
        // run() mints inside the reverting call, so that credit is rolled back.
        // A balance minted first is what shows the oracle's LINK is not taken.
        link.mint(address(oracle), 200 ether);

        vm.expectRevert(bytes("Cannot callback to LINK"));
        e.run();

        assertEq(link.balanceOf(address(oracle)), 200 ether, "oracle keeps its LINK");
        assertEq(link.balanceOf(address(e)), 0, "attacker received nothing");
        assertEq(e.stolen(), 0, "no theft recorded");
        assertEq(oracle.callback(), address(0), "callback was not stored");
    }

    /// An honest callback that is not the LINK token is stored and fulfilled, and
    /// the oracle's LINK stays where it is.
    function test_patched_honestCallbackIsFulfilled() public {
        LinkToken link = new LinkToken();
        Oracle oracle = new Oracle(link);
        link.mint(address(oracle), 200 ether);
        HonestConsumer consumer = new HonestConsumer();

        oracle.request(address(consumer), consumer.onData.selector, address(0xBEEF));
        assertEq(oracle.callback(), address(consumer), "callback stored");
        assertEq(oracle.functionId(), consumer.onData.selector, "selector stored");
        assertEq(oracle.beneficiary(), address(0xBEEF), "beneficiary stored");

        oracle.fulfill(200 ether);

        assertEq(consumer.beneficiary(), address(0xBEEF), "callback received the beneficiary");
        assertEq(consumer.value(), 200 ether, "callback received the fulfilled value");
        assertEq(link.balanceOf(address(oracle)), 200 ether, "oracle still holds 200e18");
        assertEq(link.balanceOf(address(0xBEEF)), 0, "fulfillment did not transfer LINK");
    }
}
