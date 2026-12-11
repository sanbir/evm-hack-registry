// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Wallet._resetSigners now
// requires signerPolicy == SINGLE_SIGNER || newSigners.length > 1, the same rule
// setSignerPolicy enforces. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/30497-dos-kintowallet-contract-mixbytes-none-kinto-markdown.sol";

// Patch verification for finding 30497 (KintoWallet resetSigners leaves policy 2 with one owner).
// The control (the wallet is bricked and 1000 is stuck on the original code) is the PoC's own
// test, test/30497-dos-kintowallet-contract-mixbytes-none-kinto-markdown_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding30497PatchTest is Test {
    uint256 internal constant N = 1_000 ether;
    address internal constant BOB = address(0xB0B);

    /// Owner0's signature followed by a second 65-byte slot that matches nobody:
    /// one valid signer out of two, which is what policy 2 (n-1) requires.
    function _ownerPlusBlank(Exploit e) internal view returns (bytes memory) {
        return abi.encodePacked(e.oneSig(), new bytes(65));
    }

    /// Same run, patched wallet: the reset to one owner while policy is 2 reverts, so the
    /// wallet never reaches "policy 2, one owner" and no balance can get stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Wallet wallet = e.wallet();
        Asset token = e.token();

        vm.expectRevert(bytes("owners"));
        e.run();

        // The run was rolled back: the wallet is in its deployed, valid state.
        assertEq(wallet.signerPolicy(), 1, "policy");
        assertEq(wallet.getOwnersCount(), 1, "owners");
        assertEq(token.balanceOf(address(wallet)), 0, "nothing minted");

        // The same steps one by one: arm policy 2, then try the shrink.
        wallet.armPolicyTwo(BOB);
        vm.expectRevert(bytes("owners"));
        wallet.shrinkToOne();
        assertEq(wallet.signerPolicy(), 2, "policy still 2");
        assertEq(wallet.getOwnersCount(), 2, "two owners kept");

        // The 1000 the vulnerable run leaves stuck can be executed out.
        token.mint(address(wallet), N);
        wallet.execute(N, _ownerPlusBlank(e));
        assertEq(token.balanceOf(address(wallet)), 0, "wallet emptied");
        assertEq(token.balanceOf(address(e)), N, "owner paid 1000");
        console2.log("paid to owner", token.balanceOf(address(e)));
    }

    /// A single-signer wallet (policy 1) can still reset to one owner and execute with
    /// a 65-byte signature, exactly as before.
    function test_patched_singleSignerResetAndExecute() public {
        Exploit e = new Exploit();
        Wallet wallet = e.wallet();
        Asset token = e.token();

        wallet.shrinkToOne();
        assertEq(wallet.signerPolicy(), 1, "policy");
        assertEq(wallet.getOwnersCount(), 1, "owners");
        assertEq(wallet.stepOwners(), 1, "reset recorded");

        token.mint(address(wallet), N);
        wallet.execute(N, e.oneSig());
        assertEq(token.balanceOf(address(e)), N, "owner paid 1000");
        assertEq(token.balanceOf(address(wallet)), 0, "wallet emptied");
    }

    /// The n-1 policy with two owners still validates: one good signature out of two pays,
    /// a signature set with no valid owner is rejected.
    function test_patched_policyTwoStillWorks() public {
        Exploit e = new Exploit();
        Wallet wallet = e.wallet();
        Asset token = e.token();

        wallet.armPolicyTwo(BOB);
        token.mint(address(wallet), N);

        vm.expectRevert(bytes("sig"));
        wallet.execute(N, new bytes(130));

        wallet.execute(N, _ownerPlusBlank(e));
        assertEq(token.balanceOf(address(e)), N, "owner paid 1000");
    }
}
