// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): EarnVault.convertToShares
// treats totalAssets as 0 while totalShares is 0, the donation fix Balmy shipped in
// earn-core PR 76 (SharesMath.convertToShares). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/46433-donated-reward-token-can-overflow-the-yieldaccumulator-and-r.sol";

// Patch verification for finding 46433 (a donated reward overflows the uint151 yield
// accumulator and locks the deposit). The control (the withdrawal reverts on the original
// code) is the PoC's own test,
// test/46433-donated-reward-token-can-overflow-the-yieldaccumulator-and-r_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding46433PatchTest is Test {
    uint256 internal constant MAX_UINT_151 = 2 ** 151 - 1;

    /// Same run, patched vault: the first deposit ignores the 1 ether donated before it,
    /// mints 1000 ether shares, the reward accumulator fits in uint151 and the withdrawal
    /// goes through. The exploit's check that it got 999 shares then reverts the run.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        EarnVault vault = e.vault();
        Token asset = e.asset();

        vm.expectRevert(bytes("shares"));
        e.run();

        // The run was rolled back: the vault holds only the pre-deposit donation and the
        // depositor still has its 1 ether.
        assertEq(asset.balanceOf(address(vault)), 1 ether, "vault: donation only");
        assertEq(asset.balanceOf(address(e)), 1 ether, "depositor keeps 1 ether");
        assertEq(vault.totalShares(), 0, "no shares");

        // The same steps on the same state (1 ether donated, zero shares), as a depositor:
        asset.mint(address(this), 1 ether);
        asset.approve(address(vault), 1 ether);
        vault.deposit(1 ether);
        assertEq(vault.sharesOf(address(this)), 1000 ether, "first deposit priced off zero assets");

        vault.donateReward(1 ether + 100_000);
        uint256 accum = vault.previewRewardAccum();
        assertEq(accum, 1e30 + 1e17, "1e33 * (1 ether + 100_000) / 1000 ether");
        assertLe(accum, MAX_UINT_151, "fits in uint151");

        vault.withdraw();
        assertEq(asset.balanceOf(address(this)), 1 ether, "deposit returned");
        assertEq(vault.deposited(address(this)), 0, "deposit cleared");
        assertEq(asset.balanceOf(address(vault)), 1 ether, "vault keeps the donation");
        console2.log("patched shares");
        console2.log(vault.sharesOf(address(this)));
        console2.log("patched accumulator");
        console2.log(accum);
    }

    /// Without a donation, and once the vault has shares, the patched pricing is the
    /// original formula: the guard only changes the empty-vault case. A reward accrues
    /// and the depositor withdraws.
    function test_patched_depositPricingAndWithdrawStillWork() public {
        Token asset = new Token("ASSET");
        Token reward = new Token("RWD");
        EarnVault vault = new EarnVault(asset, reward);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        // Empty vault, nothing donated: 1 ether * 1000 / (0 + 1), as before.
        asset.mint(alice, 1 ether);
        vm.startPrank(alice);
        asset.approve(address(vault), 1 ether);
        vault.deposit(1 ether);
        vm.stopPrank();
        assertEq(vault.sharesOf(alice), 1000 ether, "alice shares");

        // Non-empty vault: totalAssets is the real balance again.
        uint256 expected = uint256(2 ether) * (vault.totalShares() + 1e3) / (asset.balanceOf(address(vault)) + 1);
        assertEq(vault.convertToShares(2 ether), expected, "preview uses the balance once shares exist");
        asset.mint(bob, 2 ether);
        vm.startPrank(bob);
        asset.approve(address(vault), 2 ether);
        vault.deposit(2 ether);
        vm.stopPrank();
        assertEq(vault.sharesOf(bob), expected, "bob shares");
        assertEq(vault.totalShares(), 1000 ether + expected, "total shares");

        // A reward accrues and alice withdraws her deposit.
        vault.donateReward(1 ether);
        assertEq(vault.previewRewardAccum(), uint256(1e33) * 1 ether / vault.totalShares(), "accumulator");
        assertLe(vault.previewRewardAccum(), MAX_UINT_151, "fits");
        vm.prank(alice);
        vault.withdraw();
        assertEq(asset.balanceOf(alice), 1 ether, "alice paid");
        assertEq(asset.balanceOf(address(vault)), 2 ether, "bob's deposit stays");
    }
}
