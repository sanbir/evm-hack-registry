// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched BondEscalationResolutionModule (patch/fix.diff): pledgeAgainstDispute
// requires keccak256(abi.encode(request)) == dispute.requestId before it reads
// the bond token or the deadline, the check Prophet shipped in ValidatorLib.
import {
    BondEscalationResolutionModule,
    Dispute,
    ERC20,
    Exploit,
    Request
} from "../patch/src/test/41793-arbitrary-request-data-can-be-provided-to-module-functions-i.sol";

// Patch verification for finding 41793 (a pledge can name its own bond token).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/41793-arbitrary-request-data-can-be-provided-to-module-functions-i_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41793PatchTest is Test {
    /// Same attack, patched module: the fake request does not hash to the dispute
    /// id, so pledgeAgainstDispute reverts and the 1,000 USDC stays escrowed.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.usdc().balanceOf(address(e.module())), 1000 ether, "setup: 1000 USDC escrowed");
        assertEq(e.usdc().balanceOf(address(e)), 0, "setup: attacker holds no USDC");
        assertEq(e.module().activeToken(), address(0), "setup: no active bond token");

        vm.expectRevert(bytes("request mismatch"));
        e.run();

        assertEq(e.usdc().balanceOf(address(e.module())), 1000 ether, "USDC bond stays escrowed");
        assertEq(e.usdc().balanceOf(address(e)), 0, "attacker received nothing");
        assertEq(e.module().activeToken(), address(0), "active token unchanged");
        assertEq(e.module().againstOf(address(e.evil())), 0, "no EVIL was pledged");
        assertEq(e.evil().balanceOf(address(e)), 1 ether, "attacker still holds the EVIL");
    }

    /// A request whose hash is the dispute id still pledges that request's own
    /// bond token, the elapsed window still rejects a later pledge, and resolve
    /// pays the against side the escrowed USDC.
    function test_patched_honestRequestStillPledgesAndResolves() public {
        ERC20 usdc = new ERC20("USD Coin", "USDC");
        Request memory honest = Request({
            requestId: keccak256("honest-pricing-request"),
            bondToken: address(usdc),
            timeUntilDeadline: 1 days
        });
        bytes32 id = keccak256(abi.encode(honest));
        Dispute memory d = Dispute({requestId: id, proposer: address(0xBEEF)});
        BondEscalationResolutionModule module = new BondEscalationResolutionModule(usdc, d);
        usdc.mint(address(module), 1000 ether);
        usdc.mint(address(this), 10 ether);
        usdc.approve(address(module), 10 ether);

        module.pledgeAgainstDispute(honest, d, 10 ether);
        assertEq(module.activeToken(), address(usdc), "bond token is the request token");
        assertEq(module.againstOf(address(usdc)), 10 ether, "honest pledge recorded");
        assertEq(usdc.balanceOf(address(module)), 1010 ether, "pledge joined the escrow");
        assertEq(usdc.balanceOf(address(this)), 0, "pledger paid 10 USDC");

        Request memory fake = Request({
            requestId: keccak256("fake-request"),
            bondToken: address(usdc),
            timeUntilDeadline: block.timestamp
        });
        vm.expectRevert(bytes("request mismatch"));
        module.pledgeAgainstDispute(fake, d, 1);
        assertEq(usdc.balanceOf(address(module)), 1010 ether, "mismatched request moved nothing");
        assertEq(module.againstOf(address(usdc)), 10 ether, "pledge total unchanged");

        vm.warp(module.ESCALATION_START() + honest.timeUntilDeadline);
        vm.expectRevert(bytes("BondEscalationResolutionModule_PledgingPhaseOver"));
        module.pledgeAgainstDispute(honest, d, 1);
        assertEq(usdc.balanceOf(address(module)), 1010 ether, "closed window moved nothing");

        module.resolve();
        assertEq(usdc.balanceOf(address(this)), 1010 ether, "against side receives the pot");
        assertEq(usdc.balanceOf(address(module)), 0, "module paid out");
    }
}
