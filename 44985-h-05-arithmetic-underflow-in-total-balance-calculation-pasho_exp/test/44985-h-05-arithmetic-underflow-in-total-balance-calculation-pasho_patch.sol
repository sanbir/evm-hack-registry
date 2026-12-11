// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DepositETH._updateSharePrice
// computes ethDeposited + rewardsClaimed - ethWithdrawn and divides by that total, as the
// Pashov H-05 recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/44985-h-05-arithmetic-underflow-in-total-balance-calculation-pasho.sol";

// Patch verification for finding 44985 (DepositETH share price underflow).
// The control (the update and withdraw revert on the original code) is the PoC's own test,
// test/44985-h-05-arithmetic-underflow-in-total-balance-calculation-pasho_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44985PatchTest is Test {
    uint256 internal constant PRICE_AT_30 = uint256(100 ether) * 1e18 / 30 ether;

    /// Same run, patched DepositETH: the update and the withdraw both succeed, so the
    /// exploit's check that the update reverted fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        DepositETH dep = e.dep();
        Holder holder = e.holder();

        vm.expectRevert(bytes("update should revert"));
        e.run();

        // Rolled back: nothing moved, nothing was recorded.
        assertEq(token.balanceOf(address(dep)), 0, "no tokens stuck in DepositETH");
        assertEq(dep.sharePrice(), 0, "rolled back");

        // The same state the run builds (30 WETH delivered, 80 of rewards) now updates and pays out.
        token.mint(address(dep), 30 ether);
        dep.poke(80 ether);
        assertEq(dep.rewardsClaimed(), 80 ether, "rewards recorded");
        assertEq(dep.sharePrice(), PRICE_AT_30, "share price written from the 30 balance");

        holder.withdraw(dep, 1);
        assertEq(token.balanceOf(address(holder)), 30 ether, "holder receives the 30 WETH");
        assertEq(token.balanceOf(address(dep)), 0, "nothing locked");
        console2.log("patched sharePrice", dep.sharePrice());
    }

    /// The patched update still prices correctly: it matches the reordered reference
    /// (updateFixed), tracks further rewards, and still reverts on a genuine deficit.
    function test_patched_sharePriceTracksRewards() public {
        MockToken token = new MockToken();
        DepositETH dep = new DepositETH(token);
        DepositETH ref = new DepositETH(token);

        dep.poke(80 ether);
        ref.updateFixed(80 ether);
        assertEq(dep.sharePrice(), ref.sharePrice(), "same as the reordered reference");
        assertEq(dep.sharePrice(), PRICE_AT_30, "100 / 30");

        // 20 more of rewards: 100 + 100 - 150 = 50, price 100 / 50 = 2.
        dep.poke(20 ether);
        assertEq(dep.rewardsClaimed(), 100 ether, "rewards accumulate");
        assertEq(dep.sharePrice(), 2e18, "price from the 50 balance");

        // A real deficit (100 + 40 - 150 < 0) must still revert instead of wrapping.
        DepositETH short = new DepositETH(token);
        vm.expectRevert(stdError.arithmeticError);
        short.poke(40 ether);
        assertEq(short.sharePrice(), 0, "no price on a deficit");
    }
}
