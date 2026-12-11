// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CoreRouter records its deployer as
// `owner` (the real CoreRouter is Ownable) and liquidateSeizeUpdate transfers the 2.8% protocol
// share of the seized collateral to that owner right after booking it in protocolReward.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run().
import "../patch/src/test/58371-lend-protocol-reward-tokens-are-permanently-stuck.sol";

// Patch verification for finding 58371 (Lend: liquidation protocolReward permanently stuck).
// The control (the 2.8% share is stranded on the original code) is the PoC's own test,
// test/58371-lend-protocol-reward-tokens-are-permanently-stuck_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58371PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant BORROWER = address(0xB0B);
    address internal constant LIQUIDATOR = address(0x11C);
    address internal constant SUPPLIER = address(0x5A1);
    uint256 internal constant SEIZE = 1000e18;

    /// Same run, patched router: the protocol share leaves the router during the liquidation,
    /// so the run's check that 28e18 is stranded in the router fails and the run reverts.
    /// Replaying the same liquidation outside the exploit shows nothing is left stranded.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Collateral col = e.collateral();
        CoreRouter router = e.vuln();

        vm.expectRevert(bytes("stuck collateral != stranded reward"));
        e.run();

        // The run was rolled back: no stuck magnitude marked at the sink.
        assertEq(col.balanceOf(SINK), 0, "sink marker never minted");
        assertEq(col.balanceOf(address(router)), 0, "router untouched");

        // The same liquidation, with the protocol owner separate from the liquidator.
        (CoreRouter r, Collateral c, LendStorage s, Lendtroller lt, address market) = _deploy();
        assertEq(r.owner(), address(this), "deployer is the owner");
        c.mint(address(r), SEIZE);
        s.updateTotalInvestment(BORROWER, market, SEIZE);
        lt.setSeizeTokens(SEIZE);

        vm.prank(LIQUIDATOR);
        r.liquidate(BORROWER, market, market, 1);
        uint256 credited = s.totalInvestment(LIQUIDATOR, market);
        vm.prank(LIQUIDATOR);
        r.redeem(credited, market);

        emit log_named_uint("protocolReward booked", s.protocolReward(market));
        emit log_named_uint("paid to owner", c.balanceOf(address(this)));
        emit log_named_uint("liquidator redeemed", c.balanceOf(LIQUIDATOR));
        emit log_named_uint("left in router", c.balanceOf(address(r)));

        assertEq(s.protocolReward(market), 28e18, "2.8% still booked as protocol revenue");
        assertEq(c.balanceOf(address(this)), 28e18, "owner received the 2.8% share");
        assertEq(c.balanceOf(LIQUIDATOR), 972e18, "liquidator got 97.2%");
        assertEq(s.totalInvestment(BORROWER, market), 0, "borrower fully seized");
        assertEq(c.balanceOf(address(r)), 0, "nothing stranded in the router");
    }

    /// Honest flows still work: a partial liquidation splits 97.2% / 2.8% between liquidator
    /// and owner, other suppliers' collateral stays fully redeemable, and the router's balance
    /// always equals the sum of open investments.
    function test_patched_liquidationSplitsAndSuppliersRedeem() public {
        (CoreRouter r, Collateral c, LendStorage s, Lendtroller lt, address market) = _deploy();

        // Borrower posted 500e18, an unrelated supplier 300e18.
        c.mint(address(r), 800e18);
        s.updateTotalInvestment(BORROWER, market, 500e18);
        s.updateTotalInvestment(SUPPLIER, market, 300e18);

        // Partial liquidation of 250e18.
        lt.setSeizeTokens(250e18);
        vm.prank(LIQUIDATOR);
        r.liquidate(BORROWER, market, market, 1);

        assertEq(s.protocolReward(market), 7e18, "2.8% of 250e18");
        assertEq(c.balanceOf(address(this)), 7e18, "owner paid 7e18");
        assertEq(s.totalInvestment(LIQUIDATOR, market), 243e18, "liquidator credited 97.2%");
        assertEq(s.totalInvestment(BORROWER, market), 250e18, "borrower keeps the rest");
        assertEq(c.balanceOf(address(r)), 793e18, "router = 243 + 250 + 300");

        // A second liquidation accrues on top of the first.
        lt.setSeizeTokens(100e18);
        vm.prank(LIQUIDATOR);
        r.liquidate(BORROWER, market, market, 1);
        assertEq(s.protocolReward(market), 9.8e18, "7 + 2.8");
        assertEq(c.balanceOf(address(this)), 9.8e18, "owner paid both shares");

        // Everyone redeems their full claim; the router ends empty.
        uint256 liqClaim = s.totalInvestment(LIQUIDATOR, market);
        uint256 borrowerClaim = s.totalInvestment(BORROWER, market);
        vm.prank(LIQUIDATOR);
        r.redeem(liqClaim, market);
        vm.prank(BORROWER);
        r.redeem(borrowerClaim, market);
        vm.prank(SUPPLIER);
        r.redeem(300e18, market);

        assertEq(c.balanceOf(LIQUIDATOR), 243e18 + 97.2e18, "liquidator redeemed both credits");
        assertEq(c.balanceOf(BORROWER), 150e18, "borrower redeemed the unseized 150e18");
        assertEq(c.balanceOf(SUPPLIER), 300e18, "supplier untouched");
        assertEq(c.balanceOf(address(r)), 0, "no collateral left without an owner");

        // Guards are unchanged.
        lt.setSeizeTokens(1e18);
        vm.prank(LIQUIDATOR);
        vm.expectRevert(bytes("Insufficient collateral"));
        r.liquidate(BORROWER, market, market, 1);
    }

    function _deploy()
        internal
        returns (CoreRouter r, Collateral c, LendStorage s, Lendtroller lt, address market)
    {
        c = new Collateral();
        lt = new Lendtroller();
        s = new LendStorage();
        market = address(new LTokenMarket());
        r = new CoreRouter(s, lt, IERC20(address(c)));
    }
}
