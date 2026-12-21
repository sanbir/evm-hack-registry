// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GluexRouter.swap
// rejects a partner surplus or slippage share below MIN_SHARE before it
// computes the partner cut, the check Shieldify recommended in H-02.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs, and GluexRouterFixed is left unchanged.
import "../patch/src/test/61338-h-02-partner-can-receive-zero-share-despite-surplus-shieldif.sol";

// Patch verification for finding 61338 (partner share of 0 pays the partner 0
// and leaves surplus in the router).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61338-h-02-partner-can-receive-zero-share-despite-surplus-shieldif_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61338PatchTest is Test {
    /// Same attack, patched router: swap reverts on the zero share, so the
    /// 1000 GLX is not pulled and does not stay in the router.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("partner share too low"));
        e.run();

        assertEq(e.router().lastPartnerShare(), 0, "share was never recorded");
        assertEq(e.token().balanceOf(e.partner()), 0, "partner still unpaid");
        assertEq(e.token().balanceOf(address(e.router())), 0, "surplus did not stay in the router");
        assertEq(e.token().balanceOf(address(e)), 0, "mint rolled back with the reverted run");
    }

    /// An honest swap whose partner shares meet MIN_SHARE still pays the
    /// partner the configured cut and returns the quoted output to the caller.
    function test_patched_swapPaysPartnerWhenShareMeetsMinimum() public {
        Token token = new Token("GlueX", "GLX", 18);
        GluexRouter router = new GluexRouter(token);
        address partner = address(new Partner());

        token.mint(address(this), 1000 ether);
        token.approve(address(router), 1000 ether);

        (uint256 finalOutputAmount, uint256 surplus, uint256 slippage) = router.swap(
            RouteDescription({partner: partner, partnerSurplusShare: 10000, partnerSlippageShare: 1}),
            400 ether,
            1000 ether
        );

        assertEq(finalOutputAmount, 400 ether, "quoted output returned");
        assertEq(surplus, 600 ether, "surplus is delivered minus quote");
        assertEq(slippage, 0, "this reduction records no slippage");
        assertEq(router.lastPartnerShare(), 600 ether, "partner cut is the full surplus at 10000 bps");
        assertEq(token.balanceOf(partner), 600 ether, "partner received the surplus");
        assertEq(token.balanceOf(address(this)), 400 ether, "caller received the quote");
        assertEq(token.balanceOf(address(router)), 0, "router does not keep the surplus");

        // MIN_SHARE itself is accepted and pays a non-zero cut of a 1000 GLX surplus.
        token.mint(address(this), 1000 ether);
        token.approve(address(router), 1000 ether);
        router.swap(
            RouteDescription({partner: partner, partnerSurplusShare: router.MIN_SHARE(), partnerSlippageShare: router.MIN_SHARE()}),
            0,
            1000 ether
        );
        assertEq(router.lastPartnerShare(), 0.1 ether, "1 bp of 1000 GLX");
        assertEq(token.balanceOf(partner), 600.1 ether, "partner received the 1 bp cut");
    }
}
