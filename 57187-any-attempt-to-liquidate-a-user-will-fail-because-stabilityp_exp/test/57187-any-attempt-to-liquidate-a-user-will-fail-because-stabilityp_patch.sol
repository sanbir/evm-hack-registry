// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StabilityPool.liquidateBorrower
// covers the debt with its own crvUSD first and pulls the shortfall from reserveRTokenAddress,
// where LendingPool.deposit actually sends crvUSD. The Reserve gains the RToken-style
// transferAsset the pull needs, callable only by its registered pool (the StabilityPool).
// Everything else, including the Exploit and the run it performs, is the vulnerable file.
import "../patch/src/test/57187-any-attempt-to-liquidate-a-user-will-fail-because-stabilityp.sol";

// Patch verification for finding 57187 (StabilityPool.liquidateBorrower always reverts
// InsufficientBalance because the pool never holds crvUSD).
// The control (liquidation fails on the original code) is the PoC's own test,
// test/57187-any-attempt-to-liquidate-a-user-will-fail-because-stabilityp_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57187PatchTest is Test {
    address internal constant BORROWER = address(uint160(0xB0B));

    /// Same run, patched StabilityPool: the liquidation now succeeds, so the run's check that
    /// it failed reverts. Replaying the same lifecycle shows the borrower is liquidated.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockCrvUSD crvUSD = e.crvUSD();
        Reserve reserve = e.reserve();
        LendingPool lendingPool = e.lendingPool();
        StabilityPool sp = e.stabilityPool();
        assertEq(reserve.reservePool(), address(sp), "SP registered as the reserve's pool");

        vm.expectRevert(bytes("harm not demonstrated: liquidation should fail"));
        e.run();

        // The same state run() builds: 10_000 crvUSD deposited into the reserve, 1000 debt.
        crvUSD.mint(address(this), 10_000e18);
        crvUSD.approve(address(lendingPool), 10_000e18);
        lendingPool.deposit(address(this), 10_000e18);
        lendingPool.setDebt(BORROWER, 1000e18);
        assertEq(crvUSD.balanceOf(address(sp)), 0, "SP starts with no crvUSD, as in the PoC");

        // The SP owner (the Exploit, as in the PoC) liquidates: it no longer reverts.
        vm.prank(address(e));
        sp.liquidateBorrower(BORROWER);

        assertEq(lendingPool.getUserDebt(BORROWER), 0, "debt closed");
        assertTrue(lendingPool.liquidated(BORROWER), "borrower liquidated");
        assertEq(crvUSD.balanceOf(address(reserve)), 9000e18, "1000 pulled from the reserve");
        assertEq(crvUSD.balanceOf(address(sp)), 1000e18, "SP holds the debt amount");
        assertEq(crvUSD.allowance(address(sp), address(lendingPool)), 1000e18, "approved to the lending pool");
        console2.log("reserve after liquidation", crvUSD.balanceOf(address(reserve)));
        console2.log("SP crvUSD after liquidation", crvUSD.balanceOf(address(sp)));
    }

    /// The patched liquidation uses the SP's own crvUSD first and pulls only the shortfall;
    /// it still reverts InsufficientBalance when the reserve cannot cover it; nobody but the
    /// registered pool can move the reserve's crvUSD.
    function test_patched_liquidationPullsOnlyShortfall() public {
        MockCrvUSD crvUSD = new MockCrvUSD();
        Reserve reserve = new Reserve();
        LendingPool lendingPool = new LendingPool(crvUSD, address(reserve));
        StabilityPool sp = new StabilityPool(address(this));
        sp.initialize(address(crvUSD), address(lendingPool));

        // Reserve holds 500 deposits, SP holds 400 of its own; debt 1000 -> shortfall 600 > 500.
        crvUSD.mint(address(this), 500e18);
        crvUSD.approve(address(lendingPool), 500e18);
        lendingPool.deposit(address(this), 500e18);
        crvUSD.mint(address(sp), 400e18);
        lendingPool.setDebt(BORROWER, 1000e18);
        vm.expectRevert(InsufficientBalance.selector);
        sp.liquidateBorrower(BORROWER);
        assertEq(lendingPool.getUserDebt(BORROWER), 1000e18, "not liquidated without cover");

        // More deposits arrive: now the shortfall (600) is covered and only that is pulled.
        crvUSD.mint(address(this), 500e18);
        crvUSD.approve(address(lendingPool), 500e18);
        lendingPool.deposit(address(this), 500e18);
        sp.liquidateBorrower(BORROWER);
        assertEq(lendingPool.getUserDebt(BORROWER), 0, "debt closed");
        assertEq(crvUSD.balanceOf(address(reserve)), 400e18, "only the 600 shortfall left the reserve");
        assertEq(crvUSD.balanceOf(address(sp)), 1000e18, "400 own + 600 pulled");

        // SP that already holds enough crvUSD takes nothing from the reserve.
        address other = address(uint160(0xCAFE));
        lendingPool.setDebt(other, 300e18);
        sp.liquidateBorrower(other);
        assertEq(crvUSD.balanceOf(address(reserve)), 400e18, "reserve untouched when SP is funded");

        // The reserve's crvUSD can only be moved by its pool, and the pool is set once.
        vm.prank(address(0xBAD));
        vm.expectRevert(bytes("only reserve pool"));
        reserve.transferAsset(crvUSD, address(0xBAD), 1);
        vm.prank(address(0xBAD));
        vm.expectRevert(bytes("reserve pool already set"));
        reserve.setReservePool();

        // Still owner-only.
        vm.prank(address(0xBAD));
        vm.expectRevert(bytes("onlyManagerOrOwner"));
        sp.liquidateBorrower(BORROWER);
    }
}
