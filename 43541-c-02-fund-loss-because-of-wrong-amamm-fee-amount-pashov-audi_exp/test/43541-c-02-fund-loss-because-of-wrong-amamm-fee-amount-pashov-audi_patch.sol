// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): beforeSwap sets
// amAmmFeeAmount after the hook fee is deducted from swapFeeAmount, the fix
// Bunni shipped in commit 42c4be4. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/43541-c-02-fund-loss-because-of-wrong-amamm-fee-amount-pashov-audi.sol";

// Patch verification for finding 43541 (amAmmFeeAmount keeps the hook fee).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43541-c-02-fund-loss-because-of-wrong-amamm-fee-amount-pashov-audi_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43541PatchTest is Test {
    /// Same run, patched hook: the manager is paid 80e18 rather than 100e18, so
    /// the exploit's check for the buggy payout reverts and the fee split is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        address manager = e.manager();
        address referrer = e.referrer();
        BunniHook hook = e.hook();

        vm.expectRevert(bytes("amAmm fee"));
        e.run();

        // The run was rolled back: no fee left the swapper, the hook kept its prior 10e18.
        assertEq(token.balanceOf(manager), 0, "manager got nothing");
        assertEq(token.balanceOf(referrer), 0, "referrer got nothing");
        assertEq(token.balanceOf(address(hook)), 10e18, "hook kept prior fees");
        assertEq(token.balanceOf(address(e)), 100e18, "swapper kept the fee tokens");

        // The same swap the exploit runs now pays the reduced amAmm amount.
        // The exploit still holds the 100e18; its run() approval was rolled back.
        vm.startPrank(address(e));
        token.approve(address(hook), type(uint256).max);
        hook.beforeSwap(1000e18, 0.1e18, 0.2e18, 0.5e18);
        vm.stopPrank();
        assertEq(token.balanceOf(manager), 80e18, "amAmm paid swap fee minus hook fee");
        assertEq(token.balanceOf(referrer), 10e18, "referrer paid half the hook fee");
        assertEq(token.balanceOf(address(hook)), 20e18, "hook kept prior 10e18 plus residual 10e18");
        assertEq(hook.amAmmFeeAmount(), 80e18, "amAmmFeeAmount reduced");
        assertEq(hook.swapFeeAmount(), 80e18, "swapFeeAmount after hook fee");
        assertEq(hook.hookFeesAmount(), 20e18, "hook fee");
    }

    /// An honest swap through the patched hook still splits the fee: amAmm gets
    /// the swap fee minus the hook fee, the referrer gets half the hook fee, and
    /// the hook keeps the rest plus any prior protocol fees.
    function test_patched_swapFeeSplitStillWorks() public {
        MockToken token = new MockToken();
        address manager = address(new Receiver());
        address referrer = address(new Receiver());
        BunniHook hook = new BunniHook(token, manager, referrer);

        token.mint(address(hook), 10e18);
        token.mint(address(this), 100e18);
        token.approve(address(hook), type(uint256).max);

        hook.beforeSwap(1000e18, 0.1e18, 0.2e18, 0.5e18);

        assertEq(token.balanceOf(manager), 80e18, "amAmm 80e18");
        assertEq(token.balanceOf(referrer), 10e18, "referrer 10e18");
        assertEq(token.balanceOf(address(hook)), 20e18, "hook residual 20e18");
        assertEq(token.balanceOf(address(this)), 0, "swapper paid the 100e18 fee");
        assertEq(hook.amAmmFeeAmount(), 80e18, "stored amAmm fee");

        // Zero hook-fee modifier: amAmm receives the full swap fee and the hook
        // keeps only its prior balance.
        MockToken token2 = new MockToken();
        address manager2 = address(new Receiver());
        address referrer2 = address(new Receiver());
        BunniHook hook2 = new BunniHook(token2, manager2, referrer2);
        token2.mint(address(hook2), 10e18);
        token2.mint(address(this), 100e18);
        token2.approve(address(hook2), type(uint256).max);
        hook2.beforeSwap(1000e18, 0.1e18, 0, 0.5e18);
        assertEq(token2.balanceOf(manager2), 100e18, "no hook fee: amAmm gets the full swap fee");
        assertEq(token2.balanceOf(referrer2), 0, "no referrer payout");
        assertEq(token2.balanceOf(address(hook2)), 10e18, "hook keeps prior fees only");
    }
}
