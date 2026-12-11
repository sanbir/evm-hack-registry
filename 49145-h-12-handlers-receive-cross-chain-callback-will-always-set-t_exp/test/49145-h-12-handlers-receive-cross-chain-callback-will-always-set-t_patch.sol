// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Handler.receive_cross_chain_callback
// reads crossChainMsgStatus. Success burns (MintBurn) and settles; Failed only marks the
// source tx FAILED and leaves the escrow on the handler, as the contest's Solidity handler
// does. Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/49145-h-12-handlers-receive-cross-chain-callback-will-always-set-t.sol";

// Patch verification for finding 49145 (Chakra H-12, callback always settles and burns).
// The control (the burn happens on the original code) is the PoC's own test,
// test/49145-h-12-handlers-receive-cross-chain-callback-will-always-set-t_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49145PatchTest is Test {
    /// Same run, patched handler: the Failed callback marks the tx FAILED and burns nothing,
    /// so the exploit's check that the tx was settled fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Handler handler = e.handler();
        BridgeToken token = e.token();
        address sink = address(e.sink());

        vm.expectRevert(bytes("not settled"));
        e.run();

        // Rolled back: nothing reached the burn sink.
        assertEq(token.balanceOf(sink), 0, "nothing burned");

        // The same steps without the exploit's assertions: the escrow stays and the tx is FAILED.
        handler.create(1, 1000 ether);
        handler.receive_cross_chain_callback(1, handler.MSG_FAILED());
        (uint256 amount, uint8 status) = handler.created(1);
        assertEq(status, handler.FAILED(), "source tx marked FAILED");
        assertEq(amount, 1000 ether, "amount recorded");
        assertEq(token.balanceOf(address(handler)), 1000 ether, "escrow stays on the handler");
        assertEq(token.balanceOf(sink), 0, "nothing burned");
        console2.log("handler escrow after Failed callback");
        console2.log(token.balanceOf(address(handler)));
        console2.log("status");
        console2.log(status);
    }

    /// A Success callback still burns the escrow in MintBurn mode and settles the tx.
    function test_patched_successCallbackBurnsAndSettles() public {
        Exploit e = new Exploit();
        Handler handler = e.handler();
        BridgeToken token = e.token();
        address sink = address(e.sink());

        handler.create(7, 1000 ether);
        assertTrue(handler.receive_cross_chain_callback(7, handler.MSG_SUCCESS()), "callback returns true");
        (uint256 amount, uint8 status) = handler.created(7);
        assertEq(status, handler.SETTLED(), "settled");
        assertEq(amount, 1000 ether, "amount");
        assertEq(token.balanceOf(address(handler)), 0, "escrow burned");
        assertEq(token.balanceOf(sink), 1000 ether, "sink got the burn");

        // A failed message next to a settled one keeps only its own escrow.
        handler.create(8, 250 ether);
        handler.receive_cross_chain_callback(8, handler.MSG_FAILED());
        (, uint8 status8) = handler.created(8);
        assertEq(status8, handler.FAILED(), "failed");
        assertEq(token.balanceOf(address(handler)), 250 ether, "failed escrow kept");
        assertEq(token.balanceOf(sink), 1000 ether, "only the settled amount burned");
    }
}
