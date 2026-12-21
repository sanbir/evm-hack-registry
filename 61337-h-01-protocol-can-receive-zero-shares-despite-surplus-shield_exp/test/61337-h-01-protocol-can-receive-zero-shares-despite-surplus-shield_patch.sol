// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): settle reverts when
// protocolSlippageShare is below 3000 bps, and protocolSurplus is surplus minus
// partnerSurplus, as the deployed GluexRouter ships. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/61337-h-01-protocol-can-receive-zero-shares-despite-surplus-shield.sol";

// Patch verification for finding 61337 (protocol can receive zero shares despite surplus).
// The control (the treasury is paid 0 on the original code) is the PoC's own test,
// test/61337-h-01-protocol-can-receive-zero-shares-despite-surplus-shield_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61337PatchTest is Test {
    /// Same run, patched router: protocolSlippageShare of 0 is below the 3000 bps
    /// floor, so settle reverts and neither the partner nor the treasury is paid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        OutToken token = e.token();
        address treasury = address(e.treasury());
        address partner = address(e.partner());
        address router = address(e.router());

        assertEq(token.balanceOf(router), 300 ether, "setup: router holds 300 OUT");
        assertEq(token.balanceOf(treasury), 0, "setup: treasury empty");
        assertEq(token.balanceOf(partner), 0, "setup: partner empty");

        vm.expectRevert(GluexRouter.ProtocolSlippageShareTooLow.selector);
        e.run();

        assertEq(token.balanceOf(treasury), 0, "treasury still unpaid");
        assertEq(token.balanceOf(partner), 0, "partner got nothing");
        assertEq(token.balanceOf(router), 300 ether, "router keeps the 300 OUT");
        assertEq(e.router().lastProtocolShare(), 0, "no protocol share stored");
        assertEq(e.router().lastPartnerShare(), 0, "no partner share stored");
        assertEq(e.router().lastSurplus(), 0, "settle did not record surplus");
    }

    /// Honest settle still splits surplus and slippage. With the attack's partner
    /// shares and a 3000 bps protocol slippage share, the treasury is paid the
    /// leftover 50 surplus plus 60 slippage, and the partner is paid 100.
    function test_patched_settlePaysTreasuryAndPartner() public {
        OutToken token = new OutToken();
        Treasury treasury = new Treasury();
        Partner partner = new Partner();
        GluexRouter router = new GluexRouter(token, address(treasury), address(partner));
        token.mint(address(router), 300 ether);

        uint256 protocolShare = router.settle(100 ether, 200 ether, 5000, 2500, 3000);
        assertEq(protocolShare, 110 ether, "50 leftover surplus + 60 slippage");
        assertEq(router.lastPartnerShare(), 100 ether, "partner surplus 50 + slippage 50");
        assertEq(token.balanceOf(address(treasury)), 110 ether, "treasury paid");
        assertEq(token.balanceOf(address(partner)), 100 ether, "partner paid");
        assertEq(token.balanceOf(address(router)), 90 ether, "router keeps the rest");

        vm.expectRevert(GluexRouter.ProtocolSlippageShareTooLow.selector);
        router.settle(100 ether, 200 ether, 0, 0, 2999);
    }
}
