// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Carousel.mintRollovers burns only
// the shares worth the original deposit (originalDepositValue), as Y2K shipped in
// Y2K-Finance/Earthquake#125. The shares that hold the winnings stay in the old epoch and
// withdraw pays them. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/18536-h-4-when-rolling-over-user-will-lose-his-winnings-from-previ.sol";

// Patch verification for finding 18536 (Y2K Carousel rollover drops previous-epoch winnings).
// The control (the winnings are lost on the original code) is the PoC's own test,
// test/18536-h-4-when-rolling-over-user-will-lose-his-winnings-from-previ_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding18536PatchTest is Test {
    uint256 internal constant DEPOSIT = 1_000 ether;
    uint256 internal constant WINNINGS = 500 ether;
    uint256 internal constant CLAIM = 1_500 ether;
    uint256 internal constant FEE = 1 ether;
    uint256 internal constant EPOCH_PREV = 1;
    uint256 internal constant EPOCH_NEXT = 2;

    MiniToken internal asset;
    Carousel internal vault;
    Depositor internal user;

    function _setUpWinningRollover(uint256 deposit, uint256 claim) internal {
        asset = new MiniToken("Earthquake Asset", "EQ");
        vault = new Carousel(address(asset), FEE);
        user = new Depositor();
        asset.mint(address(user), deposit);
        asset.mint(address(this), claim - deposit);
        user.approveAndDeposit(vault, asset, EPOCH_PREV, deposit);
        asset.approve(address(vault), claim - deposit);
        vault.resolveWin(EPOCH_PREV, claim);
        user.enlist(vault, EPOCH_PREV, deposit);
    }

    /// Same run, patched Carousel: the old epoch still pays the winnings after the rollover,
    /// so the exploit's check that it pays 0 fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("old epoch paid"));
        e.run();
        assertEq(e.vaultAddr(), address(0), "run rolled back");

        // The same sequence the exploit performs, against the patched Carousel.
        _setUpWinningRollover(DEPOSIT, CLAIM);
        assertEq(vault.previewWithdraw(EPOCH_PREV, DEPOSIT), CLAIM, "entitled to 1500");
        vault.mintRollovers(EPOCH_NEXT, 1);

        // Only the shares worth the 1000 deposit were burned; the winnings' shares remain.
        uint256 leftShares = vault.balanceOf(address(user), EPOCH_PREV);
        assertEq(leftShares, vault.previewAmountInShares(EPOCH_PREV, WINNINGS), "winnings' shares kept");
        assertEq(vault.lastAssetsToMint(), DEPOSIT - FEE, "deposit minus fee rolled");
        assertEq(asset.balanceOf(address(this)), FEE, "relayer paid 1 ether");

        uint256 nextPaid = user.withdraw(vault, EPOCH_NEXT);
        uint256 oldPaid = user.withdraw(vault, EPOCH_PREV);
        assertEq(nextPaid, DEPOSIT - FEE, "next epoch pays 999");
        assertApproxEqAbs(oldPaid, WINNINGS, 1, "old epoch pays the 500 winnings");
        assertApproxEqAbs(asset.balanceOf(address(user)), CLAIM - FEE, 1, "user gets 1499");
        // Harm gone: at most 1 wei of rounding dust stays in the vault, not 500 ether.
        assertLe(asset.balanceOf(address(vault)), 1, "no winnings stuck");
        console2.log("patched next-epoch payout wei", nextPaid);
        console2.log("patched old-epoch payout wei", oldPaid);
        console2.log("patched vault left wei", asset.balanceOf(address(vault)));
    }

    /// A large win (claim 3x the deposit) no longer underflows (the point the Sherlock
    /// judge raised on the first fix commit), and the depositor still gets every asset.
    function test_patched_largeWinRolloverPaysEverything() public {
        _setUpWinningRollover(DEPOSIT, 3 * DEPOSIT);
        vault.mintRollovers(EPOCH_NEXT, 1);
        uint256 nextPaid = user.withdraw(vault, EPOCH_NEXT);
        uint256 oldPaid = user.withdraw(vault, EPOCH_PREV);
        assertEq(nextPaid, DEPOSIT - FEE, "deposit minus fee rolled");
        // Two floor divisions (shares -> assets -> shares) leave at most 2 wei of dust.
        assertApproxEqAbs(oldPaid, 2 * DEPOSIT, 2, "2000 winnings withdrawable");
        assertLe(asset.balanceOf(address(vault)), 2, "nothing stuck");
    }

    /// Plain withdraw (no rollover) and the non-winning path are unchanged: a resolved
    /// winning epoch pays claimTVL/finalTVL, and a non-winning epoch is not rolled.
    function test_patched_withdrawAndNonWinningUnchanged() public {
        _setUpWinningRollover(DEPOSIT, CLAIM);
        assertEq(user.withdraw(vault, EPOCH_PREV), CLAIM, "withdraw pays 1500");
        assertEq(asset.balanceOf(address(vault)), 0, "vault empty");

        // Epoch resolved with no win: mintRollovers mints nothing and burns nothing.
        MiniToken a2 = new MiniToken("Earthquake Asset", "EQ");
        Carousel v2 = new Carousel(address(a2), FEE);
        Depositor u2 = new Depositor();
        a2.mint(address(u2), DEPOSIT);
        u2.approveAndDeposit(v2, a2, EPOCH_PREV, DEPOSIT);
        v2.resolveWin(EPOCH_PREV, DEPOSIT);
        u2.enlist(v2, EPOCH_PREV, DEPOSIT);
        v2.mintRollovers(EPOCH_NEXT, 1);
        assertEq(v2.balanceOf(address(u2), EPOCH_PREV), DEPOSIT, "nothing burned");
        assertEq(v2.balanceOf(address(u2), EPOCH_NEXT), 0, "nothing minted");
    }
}
