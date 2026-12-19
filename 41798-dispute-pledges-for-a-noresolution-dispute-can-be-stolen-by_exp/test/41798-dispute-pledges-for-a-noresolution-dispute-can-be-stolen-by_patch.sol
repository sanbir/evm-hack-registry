// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): on NoResolution,
// claimEscalationReward sets the pledge count to pledgesForDispute plus
// pledgesAgainstDispute, the change Wonderland published in
// @defi-wonderland/prophet-modules-contracts@0.0.0-ee716ee0. Everything else is
// the vulnerable file, including BondEscalationAccountingFixed and Exploit.run.
import {
    Exploit,
    Token,
    Oracle,
    BondEscalationAccounting,
    IBondEscalationModule,
    IOracle
} from "../patch/src/test/41798-dispute-pledges-for-a-noresolution-dispute-can-be-stolen-by.sol";

// Patch verification for finding 41798 (NoResolution pays one pledge to any address).
// The control (the drain succeeds on the original code) is the PoC's own test,
// test/41798-dispute-pledges-for-a-noresolution-dispute-can-be-stolen-by_exp.sol.
//
// Run offline: forge test --offline -vv

/// A module that records how many times an address pledged each side.
contract CountingModule is IBondEscalationModule {
    mapping(address => uint256) public forOf;
    mapping(address => uint256) public againstOf;

    function set(address pledger, uint256 forN, uint256 againstN) external {
        forOf[pledger] = forN;
        againstOf[pledger] = againstN;
    }

    function pledgesForDispute(bytes32, address pledger) external view returns (uint256) {
        return forOf[pledger];
    }

    function pledgesAgainstDispute(bytes32, address pledger) external view returns (uint256) {
        return againstOf[pledger];
    }
}

contract Finding41798PatchTest is Test {
    /// Same attack, patched accounting: each sock is owed 0, so run()'s check that
    /// the attacker received 1,000 BOND reverts and the pot is unchanged.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        BondEscalationAccounting acct = e.acct();

        assertEq(token.balanceOf(address(acct)), 1000 ether, "setup pot");
        assertEq(acct.pledges(e.DISPUTE(), token), 1000 ether, "setup pledges");

        vm.expectRevert(bytes("stolen"));
        e.run();

        assertEq(token.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(token.balanceOf(address(acct)), 1000 ether, "pot intact");
        assertEq(acct.pledges(e.DISPUTE(), token), 1000 ether, "pledges intact");
        assertEq(e.stolen(), 0, "stolen rolled back");
        console2.log("patched pot");
        console2.log(token.balanceOf(address(acct)));
    }

    /// An address is paid amountPerPledger times its real pledges. NoResolution adds
    /// both sides. Won still pays only pledges-for, Lost only pledges-against.
    function test_patched_realPledgerIsPaid() public {
        Token token = new Token();
        Oracle oracle = new Oracle();
        CountingModule module = new CountingModule();
        BondEscalationAccounting acct = new BondEscalationAccounting(oracle);

        bytes32 dispute = keccak256("no-resolution-dispute");
        bytes32 request = keccak256("request");
        oracle.setStatus(dispute, IOracle.DisputeStatus.NoResolution);
        acct.setResult(dispute, token, request, 100 ether, module, 1000 ether);
        token.mint(address(acct), 1000 ether);

        address alice = address(0xA11CE);
        address stranger = address(0xB0B);
        module.set(alice, 2, 1);

        vm.prank(stranger);
        acct.claimEscalationReward(dispute, stranger);
        assertEq(acct.balanceOf(stranger, token), 0, "stranger credit");
        assertEq(acct.pledges(dispute, token), 1000 ether, "pot after stranger");

        vm.prank(alice);
        acct.claimEscalationReward(dispute, alice);
        assertEq(acct.balanceOf(alice, token), 300 ether, "2 for + 1 against");
        assertEq(acct.pledges(dispute, token), 700 ether, "pot after alice");

        vm.prank(alice);
        vm.expectRevert(BondEscalationAccounting.BondEscalationAccounting_AlreadyClaimed.selector);
        acct.claimEscalationReward(dispute, alice);

        vm.prank(alice);
        acct.withdraw(address(token));
        assertEq(token.balanceOf(alice), 300 ether, "alice paid");
        assertEq(token.balanceOf(address(acct)), 700 ether, "rest stays");
        assertEq(acct.balanceOf(alice, token), 0, "credit cleared");

        bytes32 won = keccak256("won-dispute");
        oracle.setStatus(won, IOracle.DisputeStatus.Won);
        acct.setResult(won, token, request, 100 ether, module, 500 ether);
        address carol = address(0xCA401);
        module.set(carol, 2, 5);
        vm.prank(carol);
        acct.claimEscalationReward(won, carol);
        assertEq(acct.balanceOf(carol, token), 200 ether, "won pays pledges for");
        assertEq(acct.pledges(won, token), 300 ether, "won pot");

        bytes32 lost = keccak256("lost-dispute");
        oracle.setStatus(lost, IOracle.DisputeStatus.Lost);
        acct.setResult(lost, token, request, 100 ether, module, 500 ether);
        address dave = address(0xDA7E);
        module.set(dave, 4, 1);
        vm.prank(dave);
        acct.claimEscalationReward(lost, dave);
        assertEq(acct.balanceOf(dave, token), 100 ether, "lost pays pledges against");
        assertEq(acct.pledges(lost, token), 400 ether, "lost pot");

        console2.log("alice paid");
        console2.log(token.balanceOf(alice));
        console2.log("carol credit");
        console2.log(acct.balanceOf(carol, token));
        console2.log("dave credit");
        console2.log(acct.balanceOf(dave, token));
    }
}
