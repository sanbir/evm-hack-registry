// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ValkyrieHooklet.afterSwap
// uses onlyHook, which checks bunniHook, the caller Paladin shipped in commit 333f26b.
// Everything else is the vulnerable file, including ValkyrieHookletFixed. The Exploit
// constructor binds bunniHook to the pool because this reduction deploys the hooklet
// before the pool exists.
import "../patch/src/test/61559-swaps-are-not-possible-on-pools-registered-with-bunni-due-to.sol";

// Patch verification for finding 61559 (afterSwap gated by onlyBunniHub).
// The control (the swap reverts and 1000 IN stays with the user on the original
// code) is the PoC's own test,
// test/61559-swaps-are-not-possible-on-pools-registered-with-bunni-due-to_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61559PatchTest is Test {
    /// Same run, patched hooklet: afterSwap accepts the pool, the swap pays 1000 OUT,
    /// so the run's own check that the swap reverted fails and nothing is left unpaid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token tokenIn = e.tokenIn();
        Token tokenOut = e.tokenOut();
        Pool pool = e.pool();
        ValkyrieHooklet hooklet = e.hooklet();

        assertEq(hooklet.bunniHook(), address(pool), "setup: pool bound as the hook");

        vm.expectRevert(bytes("swap should revert"));
        e.run();

        // The run was rolled back: nothing minted, nothing swapped.
        assertEq(tokenIn.balanceOf(address(e)), 0, "user holds no IN after the rollback");
        assertEq(tokenOut.balanceOf(address(e)), 0, "user holds no OUT after the rollback");
        assertEq(tokenOut.balanceOf(address(pool)), 0, "pool holds no OUT after the rollback");

        // The same steps the run performs, on the same patched contracts.
        vm.startPrank(address(e));
        tokenIn.mint(address(e), e.N());
        tokenOut.mint(address(e), e.N());
        tokenIn.approve(address(pool), e.N());
        tokenOut.approve(address(pool), e.N());
        pool.fund(e.N());
        (bool ok, uint256 outAmt) = pool.swap(e.N());
        vm.stopPrank();

        assertTrue(ok, "patched swap succeeds");
        assertEq(outAmt, e.N(), "output is N");
        assertEq(tokenIn.balanceOf(address(e)), 0, "user paid the input");
        assertEq(tokenOut.balanceOf(address(e)), e.N(), "user received 1000 OUT");
        assertEq(tokenOut.balanceOf(address(pool)), 0, "pool paid out its inventory");
        console2.log("patched: user IN", tokenIn.balanceOf(address(e)));
        console2.log("patched: user OUT", tokenOut.balanceOf(address(e)));
        console2.log("patched: pool OUT", tokenOut.balanceOf(address(pool)));
    }

    /// An honest user can still swap through the patched hooklet: the bound pool
    /// calls afterSwap, 1000 OUT is paid, and a caller that is not the hook is rejected.
    function test_patched_swapPaysTheOutput() public {
        Token tokenIn = new Token("In", "IN", 18);
        Token tokenOut = new Token("Out", "OUT", 18);
        BunniHub hub = new BunniHub();
        ValkyrieHooklet hooklet = new ValkyrieHooklet(address(hub));
        Pool pool = new Pool(tokenIn, tokenOut, address(hooklet));
        hooklet.setBunniHook(address(pool));

        tokenIn.mint(address(this), 1000 ether);
        tokenOut.mint(address(this), 1000 ether);
        tokenIn.approve(address(pool), 1000 ether);
        tokenOut.approve(address(pool), 1000 ether);
        pool.fund(1000 ether);

        (bool ok, uint256 outAmt) = pool.swap(1000 ether);
        assertTrue(ok, "honest swap succeeds");
        assertEq(outAmt, 1000 ether, "output is N");
        assertEq(tokenOut.balanceOf(address(this)), 1000 ether, "user received the output");
        assertEq(tokenIn.balanceOf(address(this)), 0, "user paid the input");
        assertEq(tokenOut.balanceOf(address(pool)), 0, "pool inventory paid out");

        vm.prank(address(hub));
        vm.expectRevert(bytes("hook"));
        hooklet.afterSwap();

        vm.expectRevert(bytes("hook"));
        hooklet.afterSwap();
    }
}
