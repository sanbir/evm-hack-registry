// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the native-amount sum in
// L1LiquidityPool.clientDepositL1Batch is a checked addition (no `unchecked` block),
// the behaviour Boba's fix (commit c6e85b4: pragma >=0.8.0 and SafeMath add) gives the
// real contract. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import {
    L1LiquidityPool,
    Exploit
} from "../patch/src/test/60700-native-tokens-from-the-l1-liquidity-pools-could-be-drained-d.sol";

// Patch verification for finding 60700 (wrapping native sum in clientDepositL1Batch).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/60700-native-tokens-from-the-l1-liquidity-pools-could-be-drained-d_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding60700PatchTest is Test {
    receive() external payable {}

    /// Same attack, patched pool: the second amount overflows the checked sum, so the
    /// batch reverts with Panic(0x11) and no credit is stored.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        L1LiquidityPool pool = e.pool();
        pool.deposit{value: 100 ether}();
        assertEq(address(pool).balance, 100 ether, "setup: LP deposit");

        vm.expectRevert(stdError.arithmeticError);
        e.run{value: 1}();

        assertEq(address(pool).balance, 100 ether, "pool keeps the LP's 100 ETH");
        assertEq(address(e).balance, 0, "attacker got nothing");
        assertEq(e.drained(), 0, "nothing drained");
        assertEq(pool.lpDeposits(address(this)), 100 ether, "LP accounting intact");
        assertEq(pool.acceptedValue(), 0, "no batch accepted");
    }

    /// An honest batch still works: amounts that add up to msg.value are accepted,
    /// stored as credits and paid out by settlement; a mismatched value still reverts.
    function test_patched_honestBatchDepositAndSettlement() public {
        L1LiquidityPool pool = new L1LiquidityPool();
        address lp = makeAddr("lp");
        vm.deal(lp, 100 ether);
        vm.prank(lp);
        pool.deposit{value: 100 ether}();

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 1 ether;
        amounts[1] = 2 ether;

        vm.expectRevert(bytes("value"));
        pool.clientDepositL1Batch{value: 2 ether}(amounts);

        pool.clientDepositL1Batch{value: 3 ether}(amounts);
        assertEq(pool.acceptedValue(), 3 ether, "sum of the batch");
        (address to0, uint256 amount0) = pool.credits(0);
        (address to1, uint256 amount1) = pool.credits(1);
        assertEq(to0, address(this));
        assertEq(amount0, 1 ether);
        assertEq(to1, address(this));
        assertEq(amount1, 2 ether);
        assertEq(address(pool).balance, 103 ether, "pool holds LP + batch");

        uint256 before = address(this).balance;
        pool.clientPayL1Settlement();
        assertEq(address(this).balance - before, 3 ether, "settlement pays the batch");
        assertEq(address(pool).balance, 100 ether, "LP's 100 ETH stays");
        assertEq(pool.lpDeposits(lp), 100 ether);
    }
}
