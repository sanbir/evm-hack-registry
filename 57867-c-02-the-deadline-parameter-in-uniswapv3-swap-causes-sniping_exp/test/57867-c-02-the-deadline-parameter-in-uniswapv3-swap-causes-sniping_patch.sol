// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DaosLive.finalize passes
// deadline = block.timestamp to exactInputSingle instead of leaving it at 0, as the
// Shieldify recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the router's checkDeadline, finalizeAtStored and the Exploit's run.
import "../patch/src/test/57867-c-02-the-deadline-parameter-in-uniswapv3-swap-causes-sniping.sol";

// Patch verification for finding 57867 (DaosLive.finalize sends the snipe with deadline 0).
// The control (the snipe reverts on the original code) is the PoC's own test,
// test/57867-c-02-the-deadline-parameter-in-uniswapv3-swap-causes-sniping_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57867PatchTest is Test {
    uint256 internal constant N = 1000 ether;

    /// Same run, patched DaosLive: finalize now succeeds and buys the 1000 tokens, so the
    /// run's check that the snipe reverted fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        DaosLive dao = e.dao();
        SnipeToken token = e.token();
        assertFalse(dao.passNow(), "same deployment as the PoC: passNow is false");

        vm.expectRevert(bytes("snipe reverts"));
        e.run();

        // The DoS is gone: the same DaosLive, with the same stored deadline of 0, finalizes.
        dao.arm(0);
        assertGt(block.timestamp, dao.storedDeadline(), "stored deadline is in the past");
        uint256 out = dao.finalize();
        assertEq(out, N, "finalize returns the 1000 tokens");
        assertEq(token.balanceOf(address(dao)), N, "DaosLive holds the 1000 tokens");
        console2.log("patched finalize amountOut");
        console2.log(out);
    }

    /// The patched finalize works whatever passNow is and at any block time, and the router
    /// still enforces its deadline: an expired deadline passed elsewhere is still rejected.
    function test_patched_finalizeSnipesAndRouterStillChecksDeadline() public {
        SnipeToken token = new SnipeToken();
        SwapRouter router = new SwapRouter(token);
        DaosLive dao = new DaosLive(router, token, N, false);

        vm.warp(1_750_000_000);
        assertEq(dao.finalize(), N, "first snipe moves N");
        assertEq(token.balanceOf(address(dao)), N, "dao holds N");

        vm.warp(1_750_000_000 + 30 days);
        assertEq(dao.finalize(), N, "a later snipe also moves N");
        assertEq(token.balanceOf(address(dao)), 2 * N, "dao holds 2N");

        // The router's check is untouched: a deadline behind the block still reverts.
        dao.arm(block.timestamp - 1);
        vm.expectRevert(bytes("Transaction too old"));
        dao.finalizeAtStored();

        // A deadline at the current block passes, the same value finalize now sends.
        dao.arm(block.timestamp);
        assertEq(dao.finalizeAtStored(), N, "deadline == block.timestamp is accepted");
        assertEq(token.balanceOf(address(dao)), 3 * N, "dao holds 3N");
    }
}
