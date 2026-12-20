// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Borrower.borrow and
// Borrower.warn price the chain native token at NATIVE_PRICE (6.29) instead of
// ETH_PRICE (2371). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/52787-h-01-incorrect-assumptions-about-chain-native-token-will-hea.sol";

// Patch verification for finding 52787 (native token priced as ETH).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/52787-h-01-incorrect-assumptions-about-chain-native-token-will-hea_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding52787PatchTest is Test {
    uint256 internal constant ANTE = 0.01 ether;
    uint256 internal constant NATIVE_DEBT = 629e14; // 0.01 * $6.29
    uint256 internal constant ETH_DEBT = 2371e16; // 0.01 * $2371
    uint256 internal constant WARN_PAYOUT = ANTE / 4;
    uint256 internal constant WARN_OUT = 15725e12; // 0.0025 * $6.29

    /// Same run, patched Borrower: 0.01 native books 0.0629 stable, so the
    /// exploit's check that it borrowed 23.71 reverts and the pool is intact.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 stable = e.stable();
        Borrower borrower = e.borrower();
        uint256 poolBefore = stable.balanceOf(address(borrower));
        assertEq(poolBefore, ETH_DEBT, "setup: pool minted 23.71");

        vm.deal(address(this), 1 ether);
        vm.expectRevert(bytes("debt"));
        e.run{value: 0.02 ether}();

        assertEq(stable.balanceOf(address(borrower)), poolBefore, "pool intact");
        assertEq(stable.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(address(borrower).balance, 0, "no ante locked");
        assertEq(borrower.debtOf(address(e)), 0, "no debt booked");
        assertEq(e.debtTaken(), 0, "run rolled back");
        emit log_named_uint("pool after revert", stable.balanceOf(address(borrower)));
        emit log_named_uint("attacker stable", stable.balanceOf(address(e)));
    }

    /// Honest borrow and warn still work: 0.01 native borrows 0.0629 stable,
    /// and warn swaps a quarter of the ante at the native price.
    function test_patched_borrowAndWarnStillWork() public {
        MockERC20 stable = new MockERC20();
        NativeSwap swapper = new NativeSwap(stable);
        Borrower borrower = new Borrower(stable, swapper);
        stable.mint(address(borrower), NATIVE_DEBT);
        stable.mint(address(swapper), WARN_OUT);

        vm.deal(address(this), ANTE);
        borrower.borrow{value: ANTE}();
        assertEq(stable.balanceOf(address(this)), NATIVE_DEBT, "native-priced debt");
        assertEq(borrower.anteOf(address(this)), ANTE, "ante posted");
        assertEq(borrower.debtOf(address(this)), NATIVE_DEBT, "debt stored");
        assertEq(address(borrower).balance, ANTE, "ante held");
        assertEq(stable.balanceOf(address(borrower)), 0, "pool paid the debt");

        borrower.warn(address(this));
        assertEq(stable.balanceOf(address(borrower)), WARN_OUT, "warn swap filled");
        assertEq(address(borrower).balance, ANTE - WARN_PAYOUT, "quarter ante swapped");
        assertEq(address(swapper).balance, WARN_PAYOUT, "swapper received payout");
        assertEq(borrower.debtOf(address(this)), NATIVE_DEBT, "debt still open");
        emit log_named_uint("honest debt", NATIVE_DEBT);
        emit log_named_uint("warn swap out", stable.balanceOf(address(borrower)));
        emit log_named_uint("ante left", address(borrower).balance);
    }
}
