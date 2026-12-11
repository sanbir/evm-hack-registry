// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): UpliftHook.afterUpdate moves the
// FeeData row to the new owner unchanged. It no longer rewrites lpTokenDepositValue to the
// current pool value, nor blockTimestampDeposit and upliftFeeBps, as the finding recommends.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/49678-fee-evasion-via-lp-token-transfer-resets-deposit-value-codeh.sol";

// Patch verification for finding 49678 (QuantAMM UpliftOnlyExample: an LP NFT transfer resets
// the uplift deposit value). The control (the fee is evaded on the original code) is the PoC's
// own test, test/49678-fee-evasion-via-lp-token-transfer-resets-deposit-value-codeh_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49678PatchTest is Test {
    /// Same run, patched hook: the transfer keeps the 100 deposit value, so Alice's removal
    /// pays the fair 820 instead of 999.5. The exploit's check that it got 999.5 reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        PoolToken token = e.token();
        UpliftHook hook = e.hook();
        Alice alice = e.alice();

        vm.expectRevert(bytes("fee evaded"));
        e.run();

        // The run was rolled back: Alice got nothing, the hook still holds the 1000.
        assertEq(token.balanceOf(address(alice)), 0, "alice paid nothing");
        assertEq(token.balanceOf(address(hook)), 1000 ether, "hook keeps the pool");
        (uint256 id, uint256 depositValue,,) = hook.feeOf(address(e));
        assertEq(id, 1, "row still with Bob");
        assertEq(depositValue, 100 ether, "original deposit value");

        // The same three steps (quote, transfer, remove) without the exploit's final checks.
        assertEq(hook.quote(100 ether), 820 ether, "fair quote");
        vm.prank(address(e));
        e.nft().transferFrom(address(e), address(alice), 1);
        (, uint256 aliceDeposit,,) = hook.feeOf(address(alice));
        assertEq(aliceDeposit, 100 ether, "deposit value survives the transfer");
        uint256 paid = alice.pull();
        assertEq(paid, 820 ether, "Alice is paid the fair 820");
        assertEq(token.balanceOf(address(alice)), 820 ether, "alice balance");
        assertEq(token.balanceOf(address(hook)), 180 ether, "the 180 uplift fee stays");
        console2.log("patched: Alice withdraws", paid);
    }

    /// The patched hook still moves positions correctly: the whole row (id, deposit value,
    /// deposit block, fee bps) goes to the new owner, the old owner's row is cleared, and a
    /// position whose deposit value equals the pool value still pays only the 5 bps floor.
    function test_patched_transferMovesRowAndFeesStillApply() public {
        PoolToken token = new PoolToken();
        LpNft nft = new LpNft();
        UpliftHook hook = new UpliftHook(token);
        nft.setHook(hook);
        token.mint(address(hook), 2000 ether);

        address bob = address(0xB0B);
        address carol = address(0xCA201);
        nft.mint(bob, 1);
        hook.setFee(bob, 1, 100 ether);
        vm.roll(50);

        vm.prank(bob);
        nft.transferFrom(bob, carol, 1);
        assertEq(nft.ownerOf(1), carol, "owner");
        (uint256 id, uint256 dv, uint32 blk, uint256 bps) = hook.feeOf(carol);
        assertEq(id, 1, "token id moved");
        assertEq(dv, 100 ether, "deposit value kept");
        assertEq(blk, 1, "deposit block kept, not the transfer block");
        assertEq(bps, 2000, "fee bps kept");
        (uint256 oldId, uint256 oldDv,,) = hook.feeOf(bob);
        assertEq(oldId, 0, "old row cleared");
        assertEq(oldDv, 0, "old deposit cleared");

        vm.prank(carol);
        assertEq(hook.removeLiquidity(carol), 820 ether, "uplift fee charged once");

        // A position deposited at the current pool value has no uplift: 5 bps floor.
        address dave = address(0xDA7E);
        nft.mint(dave, 2);
        hook.setFee(dave, 2, 1000 ether);
        assertEq(hook.removeLiquidity(dave), 999.5 ether, "no uplift: floor fee only");
        assertEq(token.balanceOf(address(hook)), 2000 ether - 820 ether - 999.5 ether, "hook balance");

        // The NFT still refuses a transfer by a non-owner record, and the hook checks the id.
        vm.expectRevert(bytes("owner"));
        nft.transferFrom(bob, dave, 1);
    }
}
