// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GenesisPoolManager.setRouter
// requires `_router != address(0)` instead of `== address(0)`, the fix Blackhole shipped.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run().
import "../patch/src/test/58333-h-01-router-address-validation-logic-error-prevents-valid-ro.sol";

// Patch verification for finding 58333 (inverted zero-address check in setRouter).
// The control (the bug on the original code) is the PoC's own test,
// test/58333-h-01-router-address-validation-logic-error-prevents-valid-ro_exp.sol.
//
// Run offline: forge test --offline -vv
contract BlackholeRouterValidationPatchTest is Test {
    /// Same run, patched manager: setRouter(validRouter) now succeeds, so the exploit's
    /// check that a valid router is rejected fails and the run reverts before it can
    /// clear the router. The router is never zeroed and no liquidity is stranded.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        GenesisPoolManager manager = e.manager();
        MockGenesisPool pool = e.pool();
        address initialRouter = address(e.initialRouter());
        uint256 balBefore = address(this).balance;

        vm.expectRevert(bytes("valid router should have been rejected"));
        e.run{value: 1 ether}();

        // The router was not cleared to address(0): launches keep a working router.
        assertEq(manager.router(), initialRouter, "router still the working one");
        assertTrue(manager.router() != address(0), "router never zeroed");
        // No liquidity is stuck in the pool and nothing was bricked.
        assertEq(pool.lockedNative(), 0, "no liquidity locked");
        assertEq(address(pool).balance, 0, "pool holds no stranded ETH");
        assertFalse(e.launchBricked(), "launch not bricked");
        assertEq(address(this).balance, balBefore, "1 ETH returned with the revert");
    }

    /// The patched setter works as intended: the owner can move to a new valid router,
    /// address(0) is rejected with "ZA", non-owners are still refused, and a pool funded
    /// with 1 ETH launches through the new router and releases its liquidity.
    function test_patched_ownerCanSetValidRouterAndLaunch() public {
        MockRouter oldRouter = new MockRouter();
        MockRouter newRouter = new MockRouter();
        MockGenesisPool pool = new MockGenesisPool();
        GenesisPoolManager m = new GenesisPoolManager(address(oldRouter));

        m.setRouter(address(newRouter));
        assertEq(m.router(), address(newRouter), "owner set a new valid router");

        vm.expectRevert(bytes("ZA"));
        m.setRouter(address(0));
        assertEq(m.router(), address(newRouter), "zero address rejected, router kept");

        vm.prank(address(0xBAD));
        vm.expectRevert(bytes("Not owner"));
        m.setRouter(address(oldRouter));

        pool.fund{value: 1 ether}();
        assertEq(pool.lockedNative(), 1 ether, "pool funded");
        m.launchPool(pool);
        assertTrue(pool.launched(), "pool launched");
        assertEq(pool.lastRouter(), address(newRouter), "launched through the new router");
        assertTrue(newRouter.wasCalled(), "new router added liquidity");
        assertFalse(oldRouter.wasCalled(), "old router unused");
        assertEq(pool.lockedNative(), 0, "liquidity released");
    }

    receive() external payable {}
}
