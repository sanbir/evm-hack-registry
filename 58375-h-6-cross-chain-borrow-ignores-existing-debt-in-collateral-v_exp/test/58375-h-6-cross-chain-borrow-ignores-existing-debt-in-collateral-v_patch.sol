// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CrossChainRouter.borrowCrossChain
// keeps the borrowed return value and sends collateral - borrowed (the remaining borrowing
// capacity) instead of the raw collateral, as the Sherlock H-6 mitigation asks. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/58375-h-6-cross-chain-borrow-ignores-existing-debt-in-collateral-v.sol";

// Patch verification for finding 58375 (LEND H-6: cross-chain borrow ignores existing debt).
// The control (the over-borrow succeeds on the original code) is the PoC's own test,
// test/58375-h-6-cross-chain-borrow-ignores-existing-debt-in-collateral-v_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58375PatchTest is Test {
    /// Same attack, patched router: the payload carries 800 - 600 = 200 of capacity, the
    /// destination check 200 >= 700 fails and nothing leaves the destination pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token usdt = e.usdt();
        CoreRouter core = e.core();
        CrossChainRouter router = e.router();

        vm.expectRevert(bytes("Insufficient collateral"));
        e.run();

        // The run was rolled back: no USDT borrowed, the pool is untouched.
        assertEq(usdt.balanceOf(address(e)), 0, "borrower got nothing");
        assertEq(usdt.balanceOf(address(core)), 0, "pool funding rolled back with the revert");
        assertEq(router.sentCollateral(), 0, "no payload recorded");

        // Same state with the pool funded outside the reverted run: the 700 borrow is
        // still refused and the pool keeps its 700.
        usdt.mint(address(core), 700e18);
        vm.prank(address(e));
        vm.expectRevert(bytes("Insufficient collateral"));
        router.borrowCrossChain(700e18, address(usdt), 2);
        assertEq(usdt.balanceOf(address(core)), 700e18, "pool keeps 700");
        assertEq(usdt.balanceOf(address(e)), 0, "borrower got nothing");
    }

    /// The patched router still serves honest borrowers: up to the remaining capacity
    /// (800 collateral - 600 borrowed = 200) the cross-chain borrow goes through, and
    /// the payload is that capacity.
    function test_patched_borrowWithinRemainingCapacity() public {
        Token usdt = new Token();
        LendStorage store = new LendStorage();
        LToken lToken = new LToken();
        CoreRouter core = new CoreRouter(usdt);
        CrossChainRouter router = new CrossChainRouter(store, core, lToken);
        usdt.mint(address(core), 700e18);

        address user = address(0xBEEF);
        vm.prank(user);
        router.borrowCrossChain(200e18, address(usdt), 2);
        assertEq(router.sentCollateral(), 200e18, "payload is remaining capacity");
        assertEq(usdt.balanceOf(user), 200e18, "borrowed exactly the remaining capacity");
        assertEq(usdt.balanceOf(address(core)), 500e18, "pool paid 200");
        assertLe(store.borrowed() + usdt.balanceOf(user), store.collateral(), "total debt within 800");
        console2.log("honest borrow within capacity", usdt.balanceOf(user));

        // One wei over the remaining capacity is refused.
        vm.prank(address(0xCAFE));
        vm.expectRevert(bytes("Insufficient collateral"));
        router.borrowCrossChain(200e18 + 1, address(usdt), 2);
        assertEq(usdt.balanceOf(address(core)), 500e18, "pool unchanged by the refused borrow");
    }
}
