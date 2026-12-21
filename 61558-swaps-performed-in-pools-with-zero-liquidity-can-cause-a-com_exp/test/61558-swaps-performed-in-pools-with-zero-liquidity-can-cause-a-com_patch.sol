// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FullRangeHook.beforeSwap
// requires liquidity > 0 before it can set hasAccruedFees, the check Cyfrin
// recommended and Paladin shipped (Valkyrie commit 46fa611). Everything else is
// byte-for-byte the vulnerable file, including FullRangeHookFixed, the Exploit
// and the run it performs.
import "../patch/src/test/61558-swaps-performed-in-pools-with-zero-liquidity-can-cause-a-com.sol";

// Patch verification for finding 61558 (zero-liquidity swap sets hasAccruedFees).
// The control (the empty swap sets the flag and the next deposit reverts on the
// original code) is the PoC's own test,
// test/61558-swaps-performed-in-pools-with-zero-liquidity-can-cause-a-com_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61558PatchTest is Test {
    /// Same run, patched hook: beforeSwap reverts while liquidity is 0, so the
    /// flag is never set and the run is rolled back. The 1000 LP never moves.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FullRangeHook hook = e.hook();
        Token token = e.token();

        vm.expectRevert(bytes(""));
        e.run();

        // The run was rolled back: nothing minted, nothing deposited.
        assertEq(token.balanceOf(address(e)), 0, "depositor holds nothing after the rollback");
        assertEq(token.balanceOf(address(hook)), 0, "hook holds nothing");
        assertEq(hook.liquidity(), 0, "position stayed empty");
        assertFalse(hook.hasAccruedFees(), "flag was not set");

        // The same steps the run performs, on the same patched hook: mint and
        // approve 1000 LP, then the empty swap. beforeSwap reverts and the
        // following deposit still lands.
        token.mint(address(this), 1000 ether);
        token.approve(address(hook), 1000 ether);
        (bool swapped,) = address(hook).call(abi.encodeWithSignature("beforeSwap()"));
        assertFalse(swapped, "empty swap rejected");
        assertFalse(hook.hasAccruedFees(), "flag stays clear");
        hook.addLiquidity(1000 ether);
        assertEq(hook.liquidity(), 1000 ether, "deposit lands");
        assertEq(token.balanceOf(address(hook)), 1000 ether, "hook holds N");
        assertEq(token.balanceOf(address(this)), 0, "depositor paid N");
        console2.log("patched: hook liquidity", hook.liquidity());
        console2.log("patched: hook LP", token.balanceOf(address(hook)));
        console2.log("patched: hasAccruedFees", hook.hasAccruedFees());
    }

    /// The patched hook still serves an honest LP: the first deposit lands on
    /// an empty position, a later swap is accepted, and a second deposit
    /// rebalances and credits the extra LP.
    function test_patched_depositAndSwapStillWork() public {
        Token token = new Token("Liquidity", "LP", 18);
        FullRangeHook hook = new FullRangeHook(token);
        token.mint(address(this), 1500 ether);
        token.approve(address(hook), 1500 ether);

        hook.addLiquidity(1000 ether);
        assertEq(hook.liquidity(), 1000 ether, "first deposit lands");
        assertEq(token.balanceOf(address(hook)), 1000 ether, "hook holds first deposit");
        assertFalse(hook.hasAccruedFees(), "no swap yet");

        hook.beforeSwap();
        assertTrue(hook.hasAccruedFees(), "swap with liquidity sets the flag");

        hook.addLiquidity(500 ether);
        assertEq(hook.liquidity(), 1500 ether, "second deposit lands after rebalance");
        assertEq(token.balanceOf(address(hook)), 1500 ether, "hook holds both deposits");
        assertEq(token.balanceOf(address(this)), 0, "depositor paid both deposits");
        assertFalse(hook.hasAccruedFees(), "rebalance cleared the flag");
    }
}
