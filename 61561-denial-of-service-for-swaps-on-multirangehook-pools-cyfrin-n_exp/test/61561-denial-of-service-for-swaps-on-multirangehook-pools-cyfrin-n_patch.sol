// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MultiRangeHook.createRange
// rejects a sixth range with "max ranges", the cap Paladin shipped in Valkyrie
// commit 7af7783. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs. MultiRangeHookFixed is left unchanged.
import "../patch/src/test/61561-denial-of-service-for-swaps-on-multirangehook-pools-cyfrin-n.sol";

// Patch verification for finding 61561 (unbounded createRange DoS on MultiRangeHook).
// The control (six ranges make the swap fail on the original code) is the PoC's own
// test, test/61561-denial-of-service-for-swaps-on-multirangehook-pools-cyfrin-n_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61561PatchTest is Test {
    /// Same attack, patched hook: the sixth createRange reverts, so run() never
    /// reaches the swap that six ranges would block.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MultiRangeHook hook = e.hook();
        Token tokenIn = e.tokenIn();
        Token tokenOut = e.tokenOut();
        Pool pool = e.pool();

        vm.expectRevert(bytes("max ranges"));
        e.run();

        // The run was rolled back: no ranges registered, no tokens minted, pool empty.
        assertEq(hook.rangeCount(), 0, "run rolled back");
        assertEq(tokenIn.balanceOf(address(e)), 0, "no IN minted");
        assertEq(tokenOut.balanceOf(address(e)), 0, "no OUT minted");
        assertEq(tokenOut.balanceOf(address(pool)), 0, "pool not funded");
        console2.log("patched rangeCount after reverted run");
        console2.log(hook.rangeCount());
    }

    /// Five ranges still swap, and a sixth createRange is rejected. afterSwap still
    /// notifies every registered range.
    function test_patched_fiveRangesStillSwap() public {
        Token tokenIn = new Token("In", "IN", 18);
        Token tokenOut = new Token("Out", "OUT", 18);
        MultiRangeHook hook = new MultiRangeHook();
        Pool pool = new Pool(tokenIn, tokenOut, address(hook));
        tokenIn.mint(address(this), 1000 ether);
        tokenOut.mint(address(this), 1000 ether);
        tokenIn.approve(address(pool), 1000 ether);
        tokenOut.approve(address(pool), 1000 ether);
        pool.fund(1000 ether);

        for (uint256 i; i < 5; ++i) {
            hook.createRange();
        }
        assertEq(hook.rangeCount(), 5, "five ranges created");

        (bool sixth,) = address(hook).call(abi.encodeWithSignature("createRange()"));
        assertFalse(sixth, "the sixth range is rejected");
        assertEq(hook.rangeCount(), 5, "cap holds");

        (bool ok, uint256 outAmt) = pool.swap(1000 ether);
        assertTrue(ok, "five ranges still swap");
        assertEq(outAmt, 1000 ether, "output is N");
        assertEq(tokenOut.balanceOf(address(this)), 1000 ether, "user received the output");
        assertEq(tokenIn.balanceOf(address(this)), 0, "user paid the input");

        address firstLp = hook.poolLpTokens(0);
        assertEq(hook.notified(firstLp, 0), 1, "afterSwap notified the first range");
        console2.log("patched five-range swap out");
        console2.log(outAmt);
    }
}
