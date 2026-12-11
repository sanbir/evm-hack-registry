// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): realizeHoldingFeesOnOpenTrade
// remembers the part of the realized holding fees it could not send to the vault, and
// closeTrade sends that part to the vault out of the collateral the diamond holds for the
// trade (Pashov's recommendation for H-01). Everything else, including the Exploit and the
// run it performs, is byte-for-byte the vulnerable file.
import "../patch/src/test/58128-h-01-holding-fees-accounting-discrepancy-when-collateral-is.sol";

// Patch verification for finding 58128 (Gains Network H-01, holding-fee accounting discrepancy).
// The control (the vault under-collects on the original code) is the PoC's own test,
// test/58128-h-01-holding-fees-accounting-discrepancy-when-collateral-is_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58128PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched code: the unsent 0.5 ETH reaches the vault on close, so the run's
    /// check that it is stuck in the diamond fails and nothing is marked as lost. Replaying
    /// the same calls by hand shows where the collateral ends up.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken token = e.collateral();
        GNSTrading gns = e.gns();
        address vault = address(e.vault());

        vm.expectRevert(bytes("stuck funds != vault shortfall"));
        e.run();
        assertEq(e.marker().balanceOf(SINK), 0, "no vault loss marked");

        // The same sequence of calls (500x on 1 ETH, 1.5 ETH of fees, +1 ETH, close).
        token.mint(address(this), 2 ether);
        token.approve(address(gns), type(uint256).max);
        gns.openTrade(0, 500, 1 ether);
        gns.accrueHoldingFees(3e15);
        gns.realizeHoldingFeesOnOpenTrade(address(this), 0, 0);
        assertEq(token.balanceOf(vault), 1 ether, "realization sends the 1 ETH available");
        assertEq(gns.realizedTradingFeesCollateralOf(address(this), 0), 1.5 ether, "full fee recorded");
        gns.increaseCollateral(0, 1 ether);
        uint256 refund = gns.closeTrade(0);

        emit log_named_uint("vault received", token.balanceOf(vault));
        emit log_named_uint("left in diamond", token.balanceOf(address(gns)));
        emit log_named_uint("trader refund", refund);

        assertEq(token.balanceOf(vault), 1.5 ether, "vault receives the full 1.5 ETH of fees");
        assertEq(token.balanceOf(address(gns)), 0, "nothing stuck in the diamond");
        assertEq(refund, 0.5 ether, "trader still gets 0.5 ETH");
        assertEq(token.balanceOf(address(this)), 0.5 ether, "trader holds the refund");
    }

    /// Fees below the collateral: realization and close work exactly as before.
    function test_patched_ordinaryFeesAndCloseUnchanged() public {
        (MiniToken token, GNSTrading gns, address vault) = _deploy();
        address trader = makeAddr("trader");
        _open(token, gns, trader, 10, 1 ether);

        gns.accrueHoldingFees(1e16); // 10 ETH position -> 0.1 ETH of fees
        gns.realizeHoldingFeesOnOpenTrade(trader, 0, 0);
        assertEq(token.balanceOf(vault), 0.1 ether, "fee sent to vault");

        vm.prank(trader);
        uint256 refund = gns.closeTrade(0);
        assertEq(refund, 0.9 ether, "trader gets collateral minus fee");
        assertEq(token.balanceOf(vault), 0.1 ether, "vault gets nothing extra");
        assertEq(token.balanceOf(address(gns)), 0, "diamond empty");
    }

    /// Fees above the collateral and no top-up: close sends nothing more, and another
    /// trader's collateral in the diamond is never used to pay this trade's unsent fees.
    function test_patched_unsentFeesNeverTakenFromOtherTrades() public {
        (MiniToken token, GNSTrading gns, address vault) = _deploy();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        _open(token, gns, alice, 500, 1 ether);
        gns.accrueHoldingFees(3e15); // alice: 1.5 ETH of fees on 1 ETH of collateral
        _open(token, gns, bob, 1, 2 ether); // bob opens after the accrual: no fees yet

        gns.realizeHoldingFeesOnOpenTrade(alice, 0, 0);
        assertEq(token.balanceOf(vault), 1 ether, "only alice's 1 ETH can be sent");

        vm.prank(alice);
        assertEq(gns.closeTrade(0), 0, "alice gets nothing back");
        assertEq(token.balanceOf(vault), 1 ether, "no extra fee without collateral to cover it");
        assertEq(token.balanceOf(address(gns)), 2 ether, "bob's 2 ETH untouched");

        vm.prank(bob);
        assertEq(gns.closeTrade(0), 2 ether, "bob closes with his full collateral");
        assertEq(token.balanceOf(address(gns)), 0, "diamond empty");
    }

    function _deploy() internal returns (MiniToken token, GNSTrading gns, address vault) {
        token = new MiniToken();
        vault = address(new Vault());
        gns = new GNSTrading(token, vault);
    }

    function _open(MiniToken token, GNSTrading gns, address trader, uint24 leverage, uint120 amount) internal {
        token.mint(trader, amount);
        vm.startPrank(trader);
        token.approve(address(gns), type(uint256).max);
        gns.openTrade(0, leverage, amount);
        vm.stopPrank();
    }
}
