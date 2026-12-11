// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CoreRouter.supply reads
// lToken.exchangeRateCurrent() instead of exchangeRateStored(), the mitigation in the
// Sherlock report. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/58378-h-9-outdated-exchange-rate-utilization-sherlock-lend-git.sol";

// Patch verification for finding 58378 (LEND H-9, stale exchange rate in CoreRouter.supply).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58378-h-9-outdated-exchange-rate-utilization-sherlock-lend-git_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58378PatchTest is Test {
    address internal constant VICTIM = 0x00000000000000000000000000000000000000B0;

    /// Same attack, patched router: the 2010 deposit is booked as the 1000 lTokens mint()
    /// really issued, so the run's check that it was booked 1005 fails and everything is
    /// rolled back. The other supplier keeps all 10000 lTokens.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        LToken lToken = e.lToken();
        CoreRouter router = e.router();
        assertEq(lToken.exchangeRateStored(), 2 ether, "setup: stale rate 2e18");

        vm.expectRevert(bytes("booked"));
        e.run();

        // Rolled back: the attacker still holds exactly its 2010, the router still holds
        // exactly the other supplier's 10000 lTokens.
        assertEq(token.balanceOf(address(e)), 2010 ether, "no profit");
        assertEq(lToken.balanceOf(address(router)), 10000 ether, "victim lTokens intact");
        assertEq(router.totalInvestment(address(e)), 0, "nothing booked");
        assertEq(router.totalInvestment(VICTIM), 10000 ether, "victim claim intact");

        // The same supply, outside the exploit's assertions: booked 1000, redeemed for 2010.
        vm.startPrank(address(e));
        token.approve(address(router), 2010 ether);
        router.supply(2010 ether, address(token));
        uint256 booked = router.totalInvestment(address(e));
        assertEq(booked, 1000 ether, "booked = lTokens actually minted");
        assertEq(lToken.balanceOf(address(router)), 11000 ether, "router holds 10000 + 1000");
        router.redeem(booked, address(lToken));
        vm.stopPrank();
        assertEq(token.balanceOf(address(e)), 2010 ether, "deposit back, no profit");
        assertEq(lToken.balanceOf(address(router)), 10000 ether, "victim not short");
        console2.log("patched booking (lTokens, 1e18)");
        console2.log(booked);
    }

    /// The patched router still works for honest suppliers: with no pending interest the
    /// booking equals the minted lTokens; after interest accrues a later supplier is booked at
    /// the higher rate and both suppliers' claims are fully backed by the router's lTokens.
    function test_patched_supplyBooksMintedLTokens() public {
        Token token = new Token();
        LToken lToken = new LToken(token);
        CoreRouter router = new CoreRouter(token, lToken);
        lToken.seed(address(router), 10000 ether, 10000 ether, 10000 ether);
        router.setInvestment(VICTIM, 10000 ether);

        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        token.mint(alice, 2010 ether);
        token.mint(bob, 4020 ether);

        // Alice's supply accrues the pending 1 percent and is booked at 2.01e18.
        vm.startPrank(alice);
        token.approve(address(router), 2010 ether);
        router.supply(2010 ether, address(token));
        vm.stopPrank();
        assertEq(router.totalInvestment(alice), 1000 ether, "alice booked 1000");
        assertEq(lToken.exchangeRateStored(), 2.01 ether, "rate after accrual");

        // Bob supplies after accrual: rate unchanged, booked exactly what was minted.
        vm.startPrank(bob);
        token.approve(address(router), 4020 ether);
        router.supply(4020 ether, address(token));
        vm.stopPrank();
        assertEq(router.totalInvestment(bob), 2000 ether, "bob booked 2000");

        // Every booked share is backed by an lToken on the router.
        assertEq(
            lToken.balanceOf(address(router)),
            router.totalInvestment(VICTIM) + router.totalInvestment(alice) + router.totalInvestment(bob),
            "router lTokens == sum of bookings"
        );

        // Both redeem in full and get their deposits back; the other supplier is untouched.
        vm.prank(alice);
        router.redeem(1000 ether, address(lToken));
        vm.prank(bob);
        router.redeem(2000 ether, address(lToken));
        assertEq(token.balanceOf(alice), 2010 ether, "alice repaid");
        assertEq(token.balanceOf(bob), 4020 ether, "bob repaid");
        assertEq(lToken.balanceOf(address(router)), 10000 ether, "other supplier's 10000 lTokens intact");
    }
}
