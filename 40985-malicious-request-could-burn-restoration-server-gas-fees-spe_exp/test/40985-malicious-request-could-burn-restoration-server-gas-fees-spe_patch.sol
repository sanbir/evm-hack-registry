// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RestorationServer.fulfill
// reverts on a contract target before it subtracts FEE or transfers it, with the
// error kairos GetRestorationProof returns. Everything else is the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/40985-malicious-request-could-burn-restoration-server-gas-fees-spe.sol";

// Patch verification for finding 40985 (a contract target spends the server fee).
// The control (the fee sticks on the original code) is the PoC's own test,
// test/40985-malicious-request-could-burn-restoration-server-gas-fees-spe_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding40985PatchTest is Test {
    /// Same run, patched server: fulfill reverts before the fee moves, so the
    /// box receives nothing and the server's 100 is not spent.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FeePot token = e.token();
        RestorationServer server = e.server();
        StuckBox box = e.box();

        vm.expectRevert(bytes("restoration is disabled for contract account"));
        e.run();

        assertEq(token.balanceOf(address(box)), 0, "nothing stuck");
        assertEq(token.balanceOf(address(server)), 0, "mint rolled back");
        assertEq(server.balance(), 0, "fund rolled back");

        // The same request, outside the reverting run: a contract target spends 0.
        token.mint(address(server), 100);
        server.fund(100);
        address target = address(e.dummy());
        vm.expectRevert(bytes("restoration is disabled for contract account"));
        server.fulfill(target);
        assertEq(token.balanceOf(address(box)), 0, "contract target moves 0");
        assertEq(server.balance(), 100, "balance kept");
        assertEq(token.balanceOf(address(server)), 100, "fee token kept");
        console2.log("patched box");
        console2.log(token.balanceOf(address(box)));
        console2.log("patched server balance");
        console2.log(server.balance());
        console2.log("patched server tokens");
        console2.log(token.balanceOf(address(server)));
    }

    /// An account with no code still pays the fee once. A contract target in
    /// between does not burn that balance, so the later account restore still pays.
    function test_patched_eoaTargetStillPaysFee() public {
        Exploit e = new Exploit();
        FeePot token = e.token();
        RestorationServer server = e.server();
        StuckBox box = e.box();
        address user = address(0xBEEF);
        assertEq(user.code.length, 0, "eoa");

        token.mint(address(server), 100);
        server.fund(100);
        server.fulfill(user);
        assertEq(token.balanceOf(address(box)), 100, "fee paid for an eoa");
        assertEq(server.balance(), 0, "balance spent");
        assertEq(token.balanceOf(address(server)), 0, "tokens left the server");

        token.mint(address(server), 100);
        server.fund(100);
        address target = address(e.dummy());
        vm.expectRevert(bytes("restoration is disabled for contract account"));
        server.fulfill(target);
        assertEq(server.balance(), 100, "contract target spends 0");
        assertEq(token.balanceOf(address(box)), 100, "no second fee");
        assertEq(token.balanceOf(address(server)), 100, "tokens kept");

        server.fulfill(user);
        assertEq(server.balance(), 0, "eoa after a rejected contract");
        assertEq(token.balanceOf(address(box)), 200, "second fee paid once");
        assertEq(token.balanceOf(address(server)), 0, "second fee transferred");
        console2.log("eoa box");
        console2.log(token.balanceOf(address(box)));
        console2.log("eoa server balance");
        console2.log(server.balance());
    }
}
