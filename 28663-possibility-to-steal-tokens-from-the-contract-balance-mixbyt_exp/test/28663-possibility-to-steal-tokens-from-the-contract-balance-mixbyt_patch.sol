// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _forceApprove grants
// only this call's amount, and _addCover reverts unless addCover returns true,
// then returns any collateral still on the router. CoverRouterFixed is unchanged.
import "../patch/src/test/28663-possibility-to-steal-tokens-from-the-contract-balance-mixbyt.sol";

/// Pulls the full approved amount inside addCover and reports success.
contract TakingProtocol is IProtocol {
    Collateral public token;

    constructor(Collateral token_) {
        token = token_;
    }

    function addCover(uint256 amount) external returns (bool) {
        token.transferFrom(msg.sender, address(this), amount);
        return true;
    }
}

/// Pulls half, returns true, and leaves the rest for the router to send back.
contract PartialProtocol is IProtocol {
    Collateral public token;

    constructor(Collateral token_) {
        token = token_;
    }

    function addCover(uint256 amount) external returns (bool) {
        token.transferFrom(msg.sender, address(this), amount / 2);
        return true;
    }
}

// Patch verification for finding 28663 (unlimited approve plus a failed addCover).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/28663-possibility-to-steal-tokens-from-the-contract-balance-mixbyt_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding28663PatchTest is Test {
    /// Same attack, patched router: addCover returns false, so the deposit reverts
    /// and the 1000 DAI never stays where the attacker can pull it.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Collateral token = e.token();
        CoverRouter router = e.router();
        Depositor depositor = e.depositor();

        vm.expectRevert(bytes("addCover"));
        e.run();

        assertEq(e.stolen(), 0, "attacker recorded no theft");
        assertEq(token.balanceOf(address(e)), 0, "attacker holds 0");
        assertEq(token.balanceOf(address(router)), 0, "router empty");
        assertEq(token.balanceOf(address(depositor)), 0, "mint rolled back");
        assertEq(token.allowance(address(router), address(e)), 0, "no allowance committed");

        token.mint(address(depositor), 1000 ether);
        vm.expectRevert(bytes("addCover"));
        depositor.fundAndBuy(router, address(e), 1000 ether);

        assertEq(token.balanceOf(address(depositor)), 1000 ether, "depositor keeps 1000");
        assertEq(token.balanceOf(address(router)), 0, "router stays empty");
        assertEq(token.balanceOf(address(e)), 0, "attacker received nothing");
        assertEq(token.allowance(address(router), address(e)), 0, "allowance not left behind");
    }

    /// An honest protocol still receives the collateral, and a partial take is
    /// completed by sending the remainder back. The router ends empty either way.
    function test_patched_honestCoverLeavesRouterEmpty() public {
        Collateral token = new Collateral();
        CoverRouter router = new CoverRouter(token);
        Depositor depositor = new Depositor(token);
        token.mint(address(depositor), 1000 ether);

        TakingProtocol protocol = new TakingProtocol(token);
        depositor.fundAndBuy(router, address(protocol), 1000 ether);
        assertEq(token.balanceOf(address(protocol)), 1000 ether, "protocol received 1000");
        assertEq(token.balanceOf(address(depositor)), 0, "depositor paid 1000");
        assertEq(token.balanceOf(address(router)), 0, "router empty");
        assertEq(token.allowance(address(router), address(protocol)), 0, "allowance spent, not max");

        token.mint(address(depositor), 1000 ether);
        PartialProtocol half = new PartialProtocol(token);
        depositor.fundAndBuy(router, address(half), 1000 ether);
        assertEq(token.balanceOf(address(half)), 500 ether, "protocol took half");
        assertEq(token.balanceOf(address(depositor)), 500 ether, "remainder returned");
        assertEq(token.balanceOf(address(router)), 0, "router empty after partial");
        assertLt(token.allowance(address(router), address(half)), type(uint256).max, "not an unlimited allowance");
    }
}
