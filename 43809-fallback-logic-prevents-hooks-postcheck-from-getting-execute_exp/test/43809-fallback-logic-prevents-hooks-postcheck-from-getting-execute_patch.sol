// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NexusAccount.fallback
// returns the handler bytes from Solidity so withHook's postCheck runs, the fix
// Biconomy shipped in PR 183. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/43809-fallback-logic-prevents-hooks-postcheck-from-getting-execute.sol";

/// Honest fallback handler: returns a constant word and does not move tokens.
contract EchoHandler {
    fallback() external payable {
        assembly {
            mstore(0x00, 0xaabbccdd00000000000000000000000000000000000000000000000000000000)
            return(0x00, 0x20)
        }
    }
}

// Patch verification for finding 43809 (fallback assembly return skips postCheck).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43809-fallback-logic-prevents-hooks-postcheck-from-getting-execute_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43809PatchTest is Test {
    /// Same attack, patched account: postCheck runs after the module pull and
    /// reverts, so run() fails its success check and the 100 NXT stays put.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.token().balanceOf(address(e.account())), 100 ether, "setup: account holds 100 NXT");

        vm.expectRevert(bytes("fallback"));
        e.run();

        assertEq(e.token().balanceOf(address(e.account())), 100 ether, "account still holds 100 NXT");
        assertEq(e.token().balanceOf(address(e)), 0, "exploit got nothing");
        assertEq(e.stolen(), 0, "stolen stays 0");
    }

    /// An honest fallback call still reaches the handler, returns its bytes, and
    /// runs postCheck. The account keeps its tokens.
    function test_patched_fallbackStillReturnsHandlerBytes() public {
        Token token = new Token();
        Hook hook = new Hook(token);
        EchoHandler handler = new EchoHandler();
        NexusAccount account = new NexusAccount(address(hook), address(handler), token);
        token.mint(address(account), 100 ether);

        (bool ok, bytes memory ret) = address(account).call(hex"12345678");
        assertTrue(ok, "honest fallback succeeds");
        assertTrue(hook.preRan(), "preCheck ran");
        assertTrue(hook.postRan(), "postCheck ran");
        assertEq(token.balanceOf(address(account)), 100 ether, "tokens stay");
        assertEq(ret.length, 32, "handler return length");
        bytes32 word;
        assembly {
            word := mload(add(ret, 0x20))
        }
        assertEq(word, bytes32(0xaabbccdd00000000000000000000000000000000000000000000000000000000), "handler bytes returned");
    }
}
