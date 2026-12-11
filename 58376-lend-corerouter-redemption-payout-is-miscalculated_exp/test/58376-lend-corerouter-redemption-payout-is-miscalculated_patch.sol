// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CoreRouter.redeem measures
// its underlying balance before and after LToken.redeem() and pays the user exactly the
// difference, instead of a payout precomputed from exchangeRateStored(). Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58376-lend-corerouter-redemption-payout-is-miscalculated.sol";

/// @dev Test-only LToken double whose redeem accrues interest first, so it pays MORE
///      than exchangeRateStored() promised (the finding's second scenario: the excess
///      would stay trapped in CoreRouter on the vulnerable code).
contract AccruingLToken is LTokenInterface, LErc20Interface {
    MockToken public underlying;
    uint256 public storedRate;
    uint256 public currentRate;

    constructor(MockToken u, uint256 storedRate_, uint256 currentRate_) {
        underlying = u;
        storedRate = storedRate_;
        currentRate = currentRate_;
    }

    function exchangeRateStored() external view returns (uint256) {
        return storedRate;
    }

    function redeem(uint256 redeemTokens) external returns (uint256) {
        storedRate = currentRate; // accrueInterest() inside redeem
        underlying.transfer(msg.sender, (redeemTokens * currentRate) / 1e18);
        return 0;
    }
}

// Patch verification for finding 58376 (CoreRouter.redeem pays a precomputed amount).
// The control (the overpayment happens on the original code) is the PoC's own test,
// test/58376-lend-corerouter-redemption-payout-is-miscalculated_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58376PatchTest is Test {
    address internal constant USER = address(0xA11CE);

    /// Same run, patched CoreRouter: the user is paid the 180e18 net the LToken sent,
    /// not the 200e18 estimate, so the exploit's check that it was overpaid fails and
    /// CoreRouter's 1000e18 reserve of other depositors' funds is untouched.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        CoreRouter router = e.vuln();
        LToken lToken = e.lToken();
        assertEq(token.balanceOf(address(router)), 1000 ether, "setup: router reserve");

        vm.expectRevert(bytes("user not overpaid at stored rate"));
        e.run();

        // The run was rolled back: reserve intact, nothing paid out.
        assertEq(token.balanceOf(address(router)), 1000 ether, "reserve untouched");
        assertEq(token.balanceOf(address(e)), 0, "nothing paid");
        assertEq(e.reserveDrained(), 0, "no drain recorded");

        // The same redeem, made by the Exploit's position outside the run's checks:
        // the user receives 180e18 net, the router's reserve stays at 1000e18.
        vm.prank(address(e));
        router.redeem(100 ether, payable(address(lToken)));
        assertEq(token.balanceOf(address(e)), 180 ether, "paid the net amount received");
        assertEq(token.balanceOf(address(router)), 1000 ether, "reserve still 1000e18");
        emit log_named_decimal_uint("paid to redeemer", token.balanceOf(address(e)), 18);
        emit log_named_decimal_uint("router reserve after", token.balanceOf(address(router)), 18);
    }

    /// The patched redeem still works for honest users: with no fee the payout equals the
    /// stored-rate amount, and the position is booked down to zero.
    function test_patched_redeemPaysWhatLTokenSends() public {
        (MockToken token, LendStorage ls, CoreRouter router) = _protocol();
        LToken lToken = new LToken(token, 2e18, 0); // no redemption fee
        ls.setUnderlying(address(lToken), address(token));
        ls.setInvestment(USER, address(lToken), 100 ether);
        token.mint(address(lToken), 200 ether);
        token.mint(address(router), 1000 ether);

        vm.prank(USER);
        assertEq(router.redeem(40 ether, payable(address(lToken))), 0, "redeem ok");
        assertEq(token.balanceOf(USER), 80 ether, "40 lTokens at rate 2");
        assertEq(ls.totalInvestment(USER, address(lToken)), 60 ether, "position booked down");

        vm.prank(USER);
        router.redeem(60 ether, payable(address(lToken)));
        assertEq(token.balanceOf(USER), 200 ether, "full position redeemed");
        assertEq(ls.totalInvestment(USER, address(lToken)), 0, "position closed");
        assertEq(token.balanceOf(address(router)), 1000 ether, "router reserve unchanged");
    }

    /// The finding's other direction: an LToken that accrues interest inside redeem pays
    /// more than exchangeRateStored() implied. The user now gets all of it; nothing is
    /// trapped in CoreRouter.
    function test_patched_accruedInterestReachesUser() public {
        (MockToken token, LendStorage ls, CoreRouter router) = _protocol();
        AccruingLToken lToken = new AccruingLToken(token, 2e18, 2.1e18);
        ls.setUnderlying(address(lToken), address(token));
        ls.setInvestment(USER, address(lToken), 100 ether);
        token.mint(address(lToken), 210 ether);

        vm.prank(USER);
        router.redeem(100 ether, payable(address(lToken)));
        assertEq(token.balanceOf(USER), 210 ether, "user gets the accrued rate");
        assertEq(token.balanceOf(address(router)), 0, "nothing trapped in the router");
    }

    function _protocol() internal returns (MockToken token, LendStorage ls, CoreRouter router) {
        token = new MockToken();
        ls = new LendStorage();
        router = new CoreRouter(ls);
    }
}
