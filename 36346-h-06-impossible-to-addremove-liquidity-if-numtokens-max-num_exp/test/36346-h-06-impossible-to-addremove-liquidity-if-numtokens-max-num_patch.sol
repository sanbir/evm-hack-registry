// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Pool.removeLiquidity takes a
// dynamic uint256[] instead of uint256[MAX_NUM_TOKENS], as Pashov recommended for Lucidly
// H-06, so amounts.length is the number of amounts actually passed. The Exploit's only
// change is the matching argument type (a uint256[] holding the same two 100-ether amounts).
import "../patch/src/test/36346-h-06-impossible-to-addremove-liquidity-if-numtokens-max-num.sol";

// Patch verification for finding 36346 (Lucidly H-06: removeLiquidity unusable when
// numTokens < MAX_NUM_TOKENS). The control (the LP stays stuck on the original code) is
// the PoC's own test, test/36346-h-06-impossible-to-addremove-liquidity-if-numtokens-max-num_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding36346PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched Pool: the 2-token pool pays the LP, so the run's
    /// require(out == 0, "paid") fails and no LOCKED-LP is marked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("paid"));
        e.run();
        // The whole run rolled back: no stuck-LP marker was minted to the sink.
        assertEq(address(e.marker()), address(0), "no LOCKED-LP marker");
        assertEq(address(e.pool()), address(0), "run rolled back");

        // The same steps outside the reverting run: seed 200 of LP and remove it with
        // the same two 100-ether amounts. The LP is paid and the reserves are cleared.
        Pool pool = new Pool();
        pool.seed(address(this), 200 ether);
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 100 ether;
        amounts[1] = 100 ether;
        uint256 out = pool.removeLiquidity(amounts, address(this));
        assertEq(out, 200 ether, "LP paid 200");
        assertEq(pool.lpOf(address(this)), 0, "LP balance cleared");
        assertEq(pool.liquidity(), 0, "reserves paid out");
        assertEq(pool.lastLen(), 2, "length is the real array length");
        assertFalse(pool.rejected(), "not rejected");
        assertEq(pool.stuckLp(), 0, "nothing stuck");
    }

    /// Two LPs withdraw one after the other from the patched 2-token pool.
    function test_patched_lpsCanRemoveLiquidity() public {
        Pool pool = new Pool();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 60 ether;
        amounts[1] = 60 ether;

        pool.seed(alice, 120 ether);
        pool.seed(bob, 80 ether);
        assertEq(pool.removeLiquidity(amounts, alice), 120 ether, "alice paid");
        assertEq(pool.liquidity(), 80 ether, "80 left");

        amounts[0] = 40 ether;
        amounts[1] = 40 ether;
        assertEq(pool.removeLiquidity(amounts, bob), 80 ether, "bob paid");
        assertEq(pool.liquidity(), 0, "pool emptied");
        assertEq(pool.lpOf(alice), 0, "alice cleared");
        assertEq(pool.lpOf(bob), 0, "bob cleared");
    }

    /// The length check still does its job: an array whose length is not numTokens
    /// (here the old 32 entries, or 3) is still rejected and pays nothing.
    function test_patched_wrongLengthStillRejected() public {
        Pool pool = new Pool();
        pool.seed(address(this), 200 ether);

        uint256[] memory thirtyTwo = new uint256[](32);
        thirtyTwo[0] = 100 ether;
        thirtyTwo[1] = 100 ether;
        assertEq(pool.removeLiquidity(thirtyTwo, address(this)), 0, "32 entries rejected");
        assertEq(pool.lastLen(), 32, "length 32 seen");

        uint256[] memory three = new uint256[](3);
        assertEq(pool.removeLiquidity(three, address(this)), 0, "3 entries rejected");
        assertTrue(pool.rejected(), "rejected");
        assertEq(pool.lpOf(address(this)), 200 ether, "LP untouched");
        assertEq(pool.liquidity(), 200 ether, "reserves untouched");
    }
}
