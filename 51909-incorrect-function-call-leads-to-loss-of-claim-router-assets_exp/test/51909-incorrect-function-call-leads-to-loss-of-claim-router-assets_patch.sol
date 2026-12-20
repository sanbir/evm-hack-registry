// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Connector._repayTokenToClaimRouter
// calls funds.repayTokenToClaimRouter, the call Halborn recommended and Concrete shipped.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// attack it runs. ConnectorFixed is unchanged.
import "../patch/src/test/51909-incorrect-function-call-leads-to-loss-of-claim-router-assets.sol";

// Patch verification for finding 51909 (repay calls requestTokenFromClaimRouter).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/51909-incorrect-function-call-leads-to-loss-of-claim-router-assets_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding51909PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched Connector: the repay pushes 30 WETH to the router, so
    /// heldAfter is 0 and the exploit's 60 WETH check reverts. The run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("not 60"));
        e.run();

        // run() deploys inside the call, so a revert leaves no token and no credit.
        assertEq(address(e.token()), address(0), "run rolled back");
        assertEq(address(e.connector()), address(0), "connector rolled back");
        assertEq(SINK.balance, 0, "sink eth");
    }

    /// An honest repay through the patched Connector still works: the 30 WETH debt
    /// is cleared by sending 30 WETH to the claim router, not by pulling from it.
    function test_patched_repayForwardsThirtyToRouter() public {
        Token token = new Token();
        ClaimRouter router = new ClaimRouter();
        FundsRequester funds = new FundsRequester(token, address(router));
        Connector connector = new Connector(token, router, funds);

        token.mint(address(router), 30 ether);
        router.approve(token, address(funds), type(uint256).max);
        token.mint(address(connector), 30 ether);
        connector.approveFunds(type(uint256).max);
        connector.setDebt(30 ether);

        connector.repayConcreteDebt(30 ether);

        assertEq(connector.concreteDebt(), 0, "debt cleared");
        assertEq(token.balanceOf(address(connector)), 0, "payment left the blueprint");
        assertEq(token.balanceOf(address(router)), 60 ether, "router holds reserve plus repayment");
        assertEq(connector.heldAfter(), 0, "heldAfter");
        assertEq(connector.routerLeft(), 60 ether, "routerLeft");
        assertEq(funds.repaid(), 30 ether, "repay pushed 30");
        assertEq(funds.requested(), 0, "request did not run");
    }
}
