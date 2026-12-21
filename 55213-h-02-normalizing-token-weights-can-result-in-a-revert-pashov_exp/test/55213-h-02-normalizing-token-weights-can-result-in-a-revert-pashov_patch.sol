// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Closure.normalize stores
// type(uint256).max when a weight equals totalWeight, the branch Burve shipped in
// ClosureDistImpl.normalize (fixes-review commit e89ebff). mulDivX256 is unchanged.
// Everything else is the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/55213-h-02-normalizing-token-weights-can-result-in-a-revert-pashov.sol";

// Patch verification for finding 55213 (normalizing a single weight reverts the swap).
// The control (the swap reverts on the original code) is the PoC's own test,
// test/55213-h-02-normalizing-token-weights-can-result-in-a-revert-pashov_exp.sol.
//
// Run offline: forge test --offline -vv
contract WeightNormalizePatchTest is Test {
    /// Same run, patched pool: the one-weight swap completes, so the run's own
    /// check reverts and the 1000 deposit does not stay in the pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 token = e.token();
        Closure pool = e.pool();
        Sink trader = e.trader();

        assertEq(pool.weights(0), 100, "single weight");
        assertEq(pool.totalWeight(), 100, "total");
        assertEq(token.balanceOf(address(pool)), 0, "pool starts empty");
        assertEq(token.balanceOf(address(e)), 1000 ether, "trader holds the deposit");

        vm.expectRevert(bytes("single weight swapped"));
        e.run();

        assertEq(token.balanceOf(address(pool)), 0, "pool does not keep 1000");
        assertEq(token.balanceOf(address(trader)), 0, "trader was not paid");
        assertEq(token.balanceOf(address(e)), 1000 ether, "deposit rolled back");
        assertEq(e.stuck(), 0, "stuck not recorded");
        assertFalse(e.swapReverted(), "swap flag not set");
        console2.log("patched run reverted; pool balance");
        console2.log(token.balanceOf(address(pool)));
    }

    /// A one-weight pool now normalizes and pays. A two-weight pool still scales
    /// through mulDivX256 and pays the same 1000. The helper still rejects equality.
    function test_patched_singleAndTwoWeightSwapsPay() public {
        MockERC20 token = new MockERC20();
        Sink trader = new Sink();

        uint256[] memory one = new uint256[](1);
        one[0] = 100;
        Closure single = new Closure(token, one);
        token.mint(address(single), 1000 ether);
        single.swap(address(trader));

        assertEq(single.weights(0), type(uint256).max, "full-scale weight");
        assertEq(single.totalWeight(), 100, "total unchanged");
        assertEq(token.balanceOf(address(trader)), 1000 ether, "single pool paid 1000");
        assertEq(token.balanceOf(address(single)), 0, "single pool empty");

        vm.expectRevert(bytes("0"));
        single.mulDivX256(100, 100);

        uint256[] memory two = new uint256[](2);
        two[0] = 1;
        two[1] = 3;
        Closure pair = new Closure(token, two);
        Sink other = new Sink();
        token.mint(address(pair), 1000 ether);
        pair.swap(address(other));

        assertEq(pair.weights(0), 1e18 / 4, "weight 1 of 4");
        assertEq(pair.weights(1), (3 * 1e18) / 4, "weight 3 of 4");
        assertEq(token.balanceOf(address(other)), 1000 ether, "two-weight pool paid 1000");
        assertEq(token.balanceOf(address(pair)), 0, "two-weight pool empty");
        console2.log("single weight stored");
        console2.log(single.weights(0));
        console2.log("two-weight paid");
        console2.log(token.balanceOf(address(other)));
    }
}
