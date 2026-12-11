// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ElytraUnstakingVaultV1's
// receiveFromDepositPool takes the transferred `amount` from the deposit pool and credits
// it, instead of comparing two balance reads taken in the same call. The Exploit (the
// deposit pool of the PoC) still sends the pre-fix one-argument calldata, through
// IElytraUnstakingVaultV1Old, because the patched vault no longer has that function.
import "../patch/src/test/63541-c-01-receivefromdepositpool-does-not-track-assets-transferre.sol";

// Patch verification for finding 63541 (receiveFromDepositPool does not track assets).
// The control (the bug locks the assets on the original code) is the PoC's own test,
// test/63541-c-01-receivefromdepositpool-does-not-track-assets-transferre_exp.sol.
//
// Run offline: forge test --offline -vv
contract ReceiveFromDepositPoolPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant USER = 0x00000000000000000000000000000000000055e2;

    uint256 internal constant AMOUNT = 10 ether;

    /// Same run, patched vault: the one-argument receiveFromDepositPool call matches no
    /// function and reverts, so the transfer-then-zero-credit sequence is rolled back:
    /// no WHYPE is stranded in the vault and no LOCKED-WHYPE is marked at the sink.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken asset = e.asset();
        ElytraUnstakingVaultV1 vault = e.vault();

        vm.expectRevert(bytes(""));
        e.run();

        assertEq(asset.balanceOf(address(vault)), 0, "no WHYPE stranded in the vault");
        assertEq(vault.claimableAssets(address(asset)), 0, "nothing credited");
        assertEq(e.lockedInVault(), 0, "run recorded no locked amount");
        assertEq(e.marker().balanceOf(SINK), 0, "no LOCKED-WHYPE marked at the sink");
        assertEq(e.sinkMarkerBalance(), 0, "sink marker balance 0");
    }

    /// The same vault the run deployed, driven by its deposit pool with the post-fix call:
    /// the 10e18 the pool transferred is credited and the withdrawer claims all of it.
    function test_patched_depositPoolCreditsAndUserClaimsFull() public {
        Exploit e = new Exploit();
        MiniToken asset = e.asset();
        ElytraUnstakingVaultV1 vault = e.vault();

        // Deposit pool (the Exploit contract) transfers the withdrawal assets in...
        asset.mint(address(vault), AMOUNT);
        // ...and reports the amount it transferred.
        vm.prank(address(e));
        vault.receiveFromDepositPool(address(asset), AMOUNT);
        assertEq(vault.claimableAssets(address(asset)), AMOUNT, "full 10e18 credited");

        uint256 paid = vault.claim(address(asset), USER);
        assertEq(paid, AMOUNT, "claim pays the full 10e18");
        assertEq(asset.balanceOf(USER), AMOUNT, "withdrawer received 10e18");
        assertEq(asset.balanceOf(address(vault)), 0, "nothing stranded in the vault");
        assertEq(vault.claimableAssets(address(asset)), 0, "claimable consumed");
    }

    /// Several batches accumulate, and only the deposit pool can credit assets.
    function test_patched_batchesAccumulateAndOnlyDepositPoolCredits() public {
        MiniToken asset = new MiniToken("Wrapped HYPE", "WHYPE");
        ElytraUnstakingVaultV1 vault = new ElytraUnstakingVaultV1(address(this));

        asset.mint(address(vault), 3 ether);
        vault.receiveFromDepositPool(address(asset), 3 ether);
        asset.mint(address(vault), 7 ether);
        vault.receiveFromDepositPool(address(asset), 7 ether);
        assertEq(vault.claimableAssets(address(asset)), AMOUNT, "3e18 + 7e18 credited");

        vm.prank(address(0xB0B));
        vm.expectRevert(bytes("not deposit pool"));
        vault.receiveFromDepositPool(address(asset), 1 ether);
        assertEq(vault.claimableAssets(address(asset)), AMOUNT, "outsider cannot credit");

        assertEq(vault.claim(address(asset), USER), AMOUNT, "claim pays both batches");
        assertEq(asset.balanceOf(USER), AMOUNT, "withdrawer received 10e18");
    }
}
