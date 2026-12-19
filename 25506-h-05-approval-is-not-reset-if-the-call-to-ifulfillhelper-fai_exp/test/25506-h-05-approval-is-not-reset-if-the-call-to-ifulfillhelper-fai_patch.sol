// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TransactionManager.fulfill
// sets the helper's allowance back to 0 in the catch, the reset Connext shipped in
// nxtp PR 39. Everything else is the vulnerable file, including Exploit.run and
// TransactionManagerFixed.
import "../patch/src/test/25506-h-05-approval-is-not-reset-if-the-call-to-ifulfillhelper-fai.sol";

/// A helper whose addFunds succeeds and pulls only half, leaving the rest approved.
/// The success path must not clear that remainder.
contract PartialHelper is IFulfillHelper {
    MockToken internal token;

    constructor(MockToken _token) {
        token = _token;
    }

    function addFunds(address, bytes32, address, uint256 amount) external {
        require(token.transferFrom(msg.sender, address(this), amount / 2), "pull");
    }
}

// Patch verification for finding 25506 (fulfill leaves the helper approved when
// addFunds reverts). The control (the attack succeeds on the original code) is the
// PoC's own test, test/25506-h-05-approval-is-not-reset-if-the-call-to-ifulfillhelper-fai_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding25506PatchTest is Test {
    /// Same attack, patched bridge: the catch clears the approval, so run()'s check
    /// that the allowance is still 1000 reverts and the later deposit is never pulled.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        BadHelper helper = e.helper();
        TransactionManager bridge = e.bridge();

        vm.expectRevert(bytes("allowance left"));
        e.run();

        // The run was rolled back: nothing minted, nothing taken.
        assertEq(token.balanceOf(e.sink()), 0, "sink empty");
        assertEq(token.balanceOf(address(bridge)), 0, "bridge holds nothing from the run");
        assertEq(token.balanceOf(e.user()), 0, "user not paid by the rolled-back run");
        assertEq(token.allowance(address(bridge), address(helper)), 0, "no leftover allowance");

        // The same steps past that check: the user is paid and the next 1000 stays.
        token.mint(address(bridge), 1_000 ether);
        bridge.fulfill(address(helper), e.user(), keccak256("tx"), 1_000 ether);
        assertEq(token.allowance(address(bridge), address(helper)), 0, "approval reset");
        assertEq(token.balanceOf(e.user()), 1_000 ether, "user paid");
        token.mint(address(bridge), 1_000 ether);
        address sink = e.sink();
        vm.expectRevert(stdError.arithmeticError);
        helper.steal(address(bridge), sink, 1_000 ether);
        assertEq(token.balanceOf(address(bridge)), 1_000 ether, "later deposit kept");
        assertEq(token.balanceOf(sink), 0, "sink still empty");
        console2.log("patched allowance after failed fulfill");
        console2.log(token.allowance(address(bridge), address(helper)));
        console2.log("bridge balance after the refused pull");
        console2.log(token.balanceOf(address(bridge)));
    }

    /// A helper whose addFunds succeeds still receives what it pulls, and the
    /// allowance it does not spend stays. The reset runs only in the catch.
    function test_patched_successfulHelperKeepsUnspentAllowance() public {
        MockToken token = new MockToken();
        PartialHelper helper = new PartialHelper(token);
        Receiver user = new Receiver();
        TransactionManager bridge = new TransactionManager(address(token), address(user));
        token.mint(address(bridge), 1_000 ether);

        bridge.fulfill(address(helper), address(user), keccak256("ok"), 1_000 ether);

        assertEq(token.balanceOf(address(helper)), 500 ether, "helper pulled half");
        assertEq(token.balanceOf(address(bridge)), 500 ether, "the other half stays");
        assertEq(token.balanceOf(address(user)), 0, "success does not also pay the fallback");
        assertEq(token.allowance(address(bridge), address(helper)), 500 ether, "unspent allowance kept");
        console2.log("unspent allowance after a successful fulfill");
        console2.log(token.allowance(address(bridge), address(helper)));
    }
}
