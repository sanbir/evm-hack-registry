// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CoreRouter records the protocol's
// reserve at deployment and, in liquidateSeizeUpdate, transfers the 2.8% seize share there
// instead of only adding it to protocolReward. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58371-h-2-protocol-rewards-tokens-permanently-stuck-sherlock-lend.sol";

// Patch verification for finding 58371 (LEND H-2: protocol seize share stuck in CoreRouter).
// The control (28 COL stranded on the original code) is the PoC's own test,
// test/58371-h-2-protocol-rewards-tokens-permanently-stuck-sherlock-lend_exp.sol.
//
// Run offline: cd 58371-h-2-protocol-rewards-tokens-permanently-stuck-sherlock-lend_exp && forge test --offline -vv
contract Finding58371PatchTest is Test {
    address constant LIQUIDATOR = address(0x1111111111111111111111111111111111111111);
    address constant GOVERNANCE = address(0x7EA5);

    /// Same run, patched router: the 28 COL share leaves the router during the liquidation,
    /// so the run's own check that 28 COL is still stranded there fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("stuck"));
        e.run();

        // Replay the same steps one by one (no final asserts) against a fresh deployment and
        // check where the 1000 COL ends up.
        Exploit fresh = new Exploit();
        Collateral col = fresh.col();
        LendStorage store = fresh.store();
        CoreRouter router = fresh.router();
        address ltoken = fresh.LTOKEN();
        address borrower = fresh.BORROWER();
        assertEq(router.protocolReserve(), address(fresh), "reserve = deployer of the protocol");

        col.mint(address(router), 1000e18);
        store.updateTotalInvestment(borrower, ltoken, 1000e18);
        vm.prank(LIQUIDATOR);
        router.liquidate(borrower, ltoken, ltoken, 1);

        assertEq(store.protocolReward(ltoken), 28e18, "28 COL booked as protocol share");
        assertEq(col.balanceOf(address(fresh)), 28e18, "the 28 COL share was paid to the reserve");
        uint256 credited = store.totalInvestment(LIQUIDATOR, ltoken);
        assertEq(credited, 972e18, "liquidator credited 972");

        vm.prank(LIQUIDATOR);
        router.redeem(credited, ltoken);
        assertEq(col.balanceOf(LIQUIDATOR), 972e18, "liquidator redeemed 972");
        assertEq(col.balanceOf(address(router)), 0, "nothing is left unowned in the router");
        assertEq(store.totalInvestment(borrower, ltoken), 0, "borrower fully seized");
    }

    /// Honest flow on a router deployed by governance: a partial liquidation pays 2.8% to the
    /// reserve, the liquidator redeems its 97.2%, and the borrower redeems what was not seized.
    function test_patched_liquidationPaysReserveAndRedeemsStillWork() public {
        Collateral col = new Collateral();
        Lendtroller lendtroller = new Lendtroller();
        LendStorage store = new LendStorage();
        vm.prank(GOVERNANCE);
        CoreRouter router = new CoreRouter(store, lendtroller, col);
        assertEq(router.protocolReserve(), GOVERNANCE, "reserve is the deployer");

        address borrower = address(0xB0B);
        address ltoken = address(0xCA0);
        col.mint(address(router), 1500e18);
        store.updateTotalInvestment(borrower, ltoken, 1500e18);

        vm.prank(LIQUIDATOR);
        router.liquidate(borrower, ltoken, ltoken, 1); // the model's lendtroller seizes 1000e18

        assertEq(col.balanceOf(GOVERNANCE), 28e18, "reserve received 2.8% of 1000");
        assertEq(store.protocolReward(ltoken), 28e18, "protocolReward records the share paid");
        assertEq(store.totalInvestment(borrower, ltoken), 500e18, "borrower keeps 500");
        assertEq(store.totalInvestment(LIQUIDATOR, ltoken), 972e18, "liquidator credited 972");

        vm.prank(LIQUIDATOR);
        router.redeem(972e18, ltoken);
        vm.prank(borrower);
        router.redeem(500e18, ltoken);

        assertEq(col.balanceOf(LIQUIDATOR), 972e18, "liquidator paid");
        assertEq(col.balanceOf(borrower), 500e18, "borrower paid");
        assertEq(col.balanceOf(address(router)), 0, "router fully settled: 28 + 972 + 500 = 1500");
    }
}
