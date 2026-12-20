// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MasterSpotter
// HandleTokenMintAndSwap mints the decoded amount to the recipient, the handler
// Halborn asked to complete. Everything else is byte-for-byte the vulnerable
// file, including FixedSpotter, the Exploit, and the run it performs.
import "../patch/src/test/51373-incomplete-implementation-of-handletokenmintandswap-in-maste.sol";

// Patch verification for finding 51373 (HandleTokenMintAndSwap decoded the event
// and returned without minting). The control (the mint is dropped on the original
// code) is the PoC's own test,
// test/51373-incomplete-implementation-of-handletokenmintandswap-in-maste_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding51373PatchTest is Test {
    uint256 internal constant AMOUNT = 1000 ether;
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    function _payload(address recipient) internal pure returns (bytes memory) {
        bytes memory eventParams = abi.encode(recipient, AMOUNT);
        return abi.encode(bytes32(0), uint256(1), uint256(1), bytes32("mint"), eventParams);
    }

    /// Same run, patched spotter: the handler mints 1,000, so the PoC's
    /// require(credited == 0) reverts and the dropped-mint marker is never written.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Bridged token = e.token();
        User user = e.user();
        Harm harm = e.harm();
        MasterSpotter spotter = e.buggy();

        vm.expectRevert(bytes("credited"));
        e.run();

        // run() reverted, so the mint inside it was rolled back with the PoC.
        assertEq(token.balanceOf(address(user)), 0, "mint rolled back with run");
        assertEq(harm.balanceOf(SINK), 0, "dropped-mint marker not written");
        assertEq(e.credited(), 0, "credited unset");
        assertEq(e.dropped(), 0, "gap unset");

        // The same patched handler, called without the exploit's require, mints.
        uint256 credited = spotter.HandleTokenMintAndSwap(_payload(address(user)));
        assertEq(credited, AMOUNT, "handler returns the decoded amount");
        assertEq(token.balanceOf(address(user)), AMOUNT, "user received the 1000");
        assertEq(spotter.seenAmount(), AMOUNT, "amount decoded");
        assertEq(spotter.seenUser(), address(user), "recipient decoded");
        assertEq(harm.balanceOf(SINK), 0, "sink still empty");
    }

    /// An honest TokenMintAndSwap payload still decodes and mints the named amount
    /// to the named recipient, and a second payload accumulates.
    function test_patched_mintAndSwapCreditsRecipient() public {
        Bridged token = new Bridged();
        MasterSpotter spotter = new MasterSpotter(address(token));
        User recipient = new User();
        User other = new User();

        uint256 credited = spotter.HandleTokenMintAndSwap(_payload(address(recipient)));
        assertEq(credited, AMOUNT, "first mint credited");
        assertEq(token.balanceOf(address(recipient)), AMOUNT, "recipient holds 1000");
        assertEq(token.balanceOf(address(other)), 0, "other user untouched");
        assertEq(spotter.seenUser(), address(recipient), "seen recipient");
        assertEq(spotter.seenAmount(), AMOUNT, "seen amount");

        uint256 second = spotter.HandleTokenMintAndSwap(_payload(address(recipient)));
        assertEq(second, AMOUNT, "second mint credited");
        assertEq(token.balanceOf(address(recipient)), 2 * AMOUNT, "recipient holds 2000");
        assertEq(token.balanceOf(address(other)), 0, "other user still untouched");
    }
}
