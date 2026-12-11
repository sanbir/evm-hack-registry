// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): L1ERC1155Bridge.finalizeWithdrawalBatch
// encodes IL2ERC1155Bridge.finalizeDepositBatch.selector for the batch reply, the fix Boba
// shipped in commit 535c64c9. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/60699-using-the-wrong-selector-causes-token-loss-during-erc1155-br.sol";

// Patch verification for finding 60699 (batch reply uses the single-deposit selector).
// The control (the batch stays on L1 with the original code) is the PoC's own test,
// test/60699-using-the-wrong-selector-causes-token-loss-during-erc1155-br_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding60699PatchTest is Test {
    /// Same run, patched bridge: the reply reaches finalizeDepositBatch, L2 refunds the
    /// 1000, and the exploit's check that the batch stayed on L1 fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        L1ERC1155Bridge l1 = e.l1();

        vm.expectRevert(bytes("batch was refunded"));
        e.run();

        // The run was rolled back: nothing is escrowed on L1.
        assertEq(token.balanceOf(address(l1)), 0, "bridge holds nothing");
        assertEq(e.stuck(), 0, "no stuck amount recorded");

        // The same batch, done by a user directly, comes back in full.
        uint256[] memory ids = new uint256[](2);
        uint256[] memory amounts = new uint256[](2);
        ids[0] = 1;
        ids[1] = 2;
        amounts[0] = 400 ether;
        amounts[1] = 600 ether;
        token.mint(address(this), 1000 ether);
        token.approve(address(l1), 1000 ether);
        l1.finalizeWithdrawalBatch(address(this), ids, amounts, true);

        assertEq(token.balanceOf(address(this)), 1000 ether, "user got the 1000 back");
        assertEq(token.balanceOf(address(l1)), 0, "bridge kept nothing");
        console2.log("user balance after the batch reply");
        console2.log(token.balanceOf(address(this)));
    }

    /// The patched bridge still escrows when no reply is needed, and the batch reply
    /// refunds exactly the sum of the batch amounts (not more, not less).
    function test_patched_batchEscrowAndRefund() public {
        Token token = new Token("Bridged 1155", "B1155", 18);
        L1ERC1155Bridge l1 = new L1ERC1155Bridge(token);
        L2ERC1155Bridge l2 = new L2ERC1155Bridge(address(l1));
        l1.setL2(address(l2));

        address alice = makeAddr("alice");
        token.mint(alice, 2000 ether);
        vm.prank(alice);
        token.approve(address(l1), type(uint256).max);

        uint256[] memory ids = new uint256[](3);
        uint256[] memory amounts = new uint256[](3);
        ids[0] = 1;
        ids[1] = 2;
        ids[2] = 3;
        amounts[0] = 100 ether;
        amounts[1] = 250 ether;
        amounts[2] = 650 ether;

        // No reply needed: the bridge keeps the 1000 escrowed (normal withdrawal).
        l1.finalizeWithdrawalBatch(alice, ids, amounts, false);
        assertEq(token.balanceOf(address(l1)), 1000 ether, "escrowed");
        assertEq(token.balanceOf(alice), 1000 ether, "alice paid 1000");

        // Reply needed: the batch selector reaches L2, which refunds the batch sum.
        l1.finalizeWithdrawalBatch(alice, ids, amounts, true);
        assertEq(token.balanceOf(alice), 1000 ether, "batch refunded in full");
        assertEq(token.balanceOf(address(l1)), 1000 ether, "only the first batch stays escrowed");

        // Only L2 may trigger a refund.
        vm.expectRevert(bytes("l2"));
        l1.refund(alice, 1 ether);
    }
}
