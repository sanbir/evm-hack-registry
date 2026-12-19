// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): signature checks are
// ERC-1271 only, the change Coinbase shipped in spend-permissions PR 6. The
// Exploit and the attack it runs are unchanged.
import "../patch/src/test/41992-erc-6492-implementation-allows-draining-wallet-funds-by-mani.sol";

// Patch verification for finding 41992 (ERC-6492 side effect drains the wallet).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/41992-erc-6492-implementation-allows-draining-wallet-funds-by-mani_exp.sol.
//
// Run offline: forge test --offline -vv
contract Erc6492PatchTest is Test {
    /// Same attack, patched manager: the 0x6492 wrapper is not executed, so
    /// approveWithSignature reverts and the wallet keeps its 10 WETH.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.weth().balanceOf(address(e.wallet())), 10 ether, "setup wallet");
        assertEq(e.weth().balanceOf(address(e)), 0, "setup attacker");
        assertEq(abi.decode(e.wallet().owners(0), (address)), e.OWNER(), "setup owner 0");

        vm.expectRevert(bytes("sig"));
        e.run();

        assertEq(e.weth().balanceOf(address(e.wallet())), 10 ether, "wallet keeps 10");
        assertEq(e.weth().balanceOf(address(e)), 0, "attacker got nothing");
        assertFalse(e.manager().approved(), "not approved");
        assertFalse(e.manager().sideEffectCalled(), "batch not called");
        assertEq(abi.decode(e.wallet().owners(0), (address)), e.OWNER(), "owner 0 stays");
        assertEq(e.wallet().owners(2).length, 0, "index 2 stays empty");
        assertEq(e.wallet().nextOwnerIndex(), 2, "next index unchanged");
    }

    /// An honest approval is a plain ERC-1271 signature at owner index 0.
    /// It is stored, and the wallet's 10 WETH does not move.
    function test_patched_plainSignatureApprovesWithoutMovingWeth() public {
        Exploit e = new Exploit();
        bytes memory signature = abi.encode(uint256(0), e.OWNER_SIG());

        e.manager().approveWithSignature(e.PERM_HASH(), signature);

        assertTrue(e.manager().approved(), "approved");
        assertFalse(e.manager().sideEffectCalled(), "no batch");
        assertEq(e.weth().balanceOf(address(e.wallet())), 10 ether, "wallet keeps 10");
        assertEq(e.weth().balanceOf(address(e)), 0, "spender got nothing");
        assertEq(abi.decode(e.wallet().owners(0), (address)), e.OWNER(), "owner index 0 unchanged");
        assertEq(e.wallet().nextOwnerIndex(), 2, "owners not rewritten");
    }
}
