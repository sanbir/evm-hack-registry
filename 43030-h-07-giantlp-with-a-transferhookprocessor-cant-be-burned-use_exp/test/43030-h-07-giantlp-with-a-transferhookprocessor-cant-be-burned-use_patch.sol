// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): beforeTokenTransfer
// skips reward distribution when `_to` is address(0), the guard Stakehouse kept
// in the later GiantMevAndFeesPool. withdrawETH also burns GiantLP before
// decrementing idleETH, the order Stakehouse shipped in _withdrawETH, so the
// unblocked burn does not drain the principal as a phantom reward. Everything
// else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/43030-h-07-giantlp-with-a-transferhookprocessor-cant-be-burned-use.sol";

// Patch verification for finding 43030 (GiantLP burn reverts when a
// transferHookProcessor is set). The control (withdrawETH reverts on the
// original code) is the PoC's own test,
// test/43030-h-07-giantlp-with-a-transferhookprocessor-cant-be-burned-use_exp.sol.
//
// Run offline: forge test --offline -vv
contract GiantLPBurnPatchTest is Test {
    receive() external payable {}

    /// Same attack, patched pool: withdrawETH burns GiantLP and returns the
    /// 4 ETH, so the exploit's require(!withdrawSucceeded) fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        GiantMevAndFeesPool pool = e.pool();
        GiantLP lp = pool.lpTokenETH();

        uint256 amount = e.DEPOSIT_AMOUNT();
        vm.expectRevert(bytes("withdrawETH should have reverted (burn is broken)"));
        e.run{value: amount}();

        // run() rolled back. Replay the same deposit/withdraw path on the patched pool
        // and assert the depositor recovers the 4 ETH.
        vm.deal(address(e), amount);
        vm.prank(address(e));
        pool.depositETH{value: amount}(amount);
        assertEq(lp.balanceOf(address(e)), amount, "depositor holds GiantLP");
        assertEq(pool.idleETH(), amount, "deposit is idle");

        vm.prank(address(e));
        pool.withdrawETH(amount);

        assertEq(address(e).balance, amount, "depositor recovered 4 ETH");
        assertEq(lp.balanceOf(address(e)), 0, "GiantLP burned");
        assertEq(pool.idleETH(), 0, "idleETH cleared");
        assertEq(address(pool).balance, 0, "pool holds no frozen ETH");
    }

    /// Honest users can still deposit and withdraw: GiantLP is minted, then
    /// burned, and the 4 ETH comes back.
    function test_patched_withdrawETHReturnsDeposit() public {
        GiantMevAndFeesPool pool = new GiantMevAndFeesPool();
        GiantLP lp = pool.lpTokenETH();

        address user = makeAddr("feesAndMevUserOne");
        vm.deal(user, 4 ether);

        vm.startPrank(user);
        pool.depositETH{value: 4 ether}(4 ether);
        assertEq(lp.balanceOf(user), 4 ether, "minted GiantLP");
        assertEq(pool.idleETH(), 4 ether, "idle after deposit");

        pool.withdrawETH(4 ether);
        vm.stopPrank();

        assertEq(user.balance, 4 ether, "user withdrew 4 ETH");
        assertEq(lp.balanceOf(user), 0, "GiantLP burned");
        assertEq(lp.totalSupply(), 0, "supply cleared");
        assertEq(pool.idleETH(), 0, "idleETH cleared");
        assertEq(address(pool).balance, 0, "pool empty");
    }
}
