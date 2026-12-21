// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): while
// isBridgedTokensTransferLocked, bridgeSend requires to == from, because this
// stand-in burns the from argument. That is the reduction of the recipient
// check THORWallet added to Titn._send (commit 059afd5), which burns msg.sender.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/55397-h-2-the-user-can-send-tokens-to-any-address-by-using-two-bri.sol";

// Patch verification for finding 55397 (bridge send bypasses the TITN transfer lock).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/55397-h-2-the-user-can-send-tokens-to-any-address-by-using-two-bri_exp.sol.
//
// Run offline: forge test --offline -vv
contract BridgeBypassTransferLockPatchTest is Test {
    /// Same attack, patched Titn: the bridge to USER2 reverts, so the locked
    /// holder cannot credit tokens to another address.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        Titn titn = exp.titn();
        address user1 = address(exp.user1());

        assertEq(titn.balanceOf(user1), exp.AMOUNT(), "setup: user1 holds the locked balance");
        assertEq(titn.balanceOf(exp.USER2()), 0, "setup: USER2 empty");

        vm.expectRevert(bytes("Must bridge to your own address"));
        exp.run();

        assertEq(titn.balanceOf(exp.USER2()), 0, "USER2 received nothing");
        assertEq(titn.balanceOf(user1), exp.AMOUNT(), "user1 kept the locked tokens");
        assertFalse(titn.isBridgedTokenHolder(exp.USER2()), "USER2 was not marked bridged");
    }

    /// Honest flows through the patched bridge and the existing lock still work:
    /// a holder can bridge to their own address, a third party cannot debit
    /// another holder while the lock is on, a direct transfer to the allowed
    /// contract still succeeds, and once the lock is cleared a bridge may name
    /// another recipient.
    function test_patched_selfBridgeAndAllowedTransfer() public {
        Titn titn = new Titn(address(this), address(0xE1), 0);
        BridgedUser user = new BridgedUser(titn);
        titn.bridgeCredit(address(user), 1 ether);

        assertFalse(user.tryDirectTransfer(address(0x2222), 1 ether), "direct transfer to a stranger stays locked");
        assertEq(titn.balanceOf(address(0x2222)), 0, "stranger still empty");

        user.bridgeTo(address(user), 1 ether);
        assertEq(titn.balanceOf(address(user)), 1 ether, "self-bridge returns the balance to the sender");
        assertTrue(titn.isBridgedTokenHolder(address(user)), "sender stays a bridged holder");

        // A third party must not burn another holder and credit itself while locked.
        vm.prank(address(0x2222));
        vm.expectRevert(bytes("Must bridge to your own address"));
        titn.bridgeSend(address(user), address(0x2222), 1 ether);
        assertEq(titn.balanceOf(address(user)), 1 ether, "holder kept the locked tokens");
        assertEq(titn.balanceOf(address(0x2222)), 0, "third party received nothing");
        assertFalse(titn.isBridgedTokenHolder(address(0x2222)), "third party was not marked bridged");

        address staking = address(0xBEEF);
        titn.setTransferAllowedContract(staking);
        assertTrue(user.tryDirectTransfer(staking, 0.4 ether), "transfer to the allowed contract still works");
        assertEq(titn.balanceOf(staking), 0.4 ether, "allowed contract credited");
        assertEq(titn.balanceOf(address(user)), 0.6 ether, "sender debited");

        // isBridgedTokensTransferLocked is the low byte of slot 2; owner occupies the rest.
        bytes32 slot2 = vm.load(address(titn), bytes32(uint256(2)));
        vm.store(address(titn), bytes32(uint256(2)), slot2 & ~bytes32(uint256(0xff)));
        assertFalse(titn.isBridgedTokensTransferLocked(), "lock cleared");

        user.bridgeTo(address(0x2222), 0.6 ether);
        assertEq(titn.balanceOf(address(0x2222)), 0.6 ether, "unlocked bridge may name another recipient");
        assertEq(titn.balanceOf(address(user)), 0, "sender emptied after the unlocked bridge");
    }
}
