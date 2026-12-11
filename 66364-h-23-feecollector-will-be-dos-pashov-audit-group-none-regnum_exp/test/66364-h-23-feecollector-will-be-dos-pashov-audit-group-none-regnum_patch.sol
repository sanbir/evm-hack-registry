// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeeCollector.claimNFTUnderlying
// only calls targets the fee manager has whitelisted, as the later RAAC FeeCollector does
// (TargetNotWhitelisted). Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/66364-h-23-feecollector-will-be-dos-pashov-audit-group-none-regnum.sol";

// Patch verification for finding 66364 (Pashov H-23, FeeCollector will be DoS'd).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66364-h-23-feecollector-will-be-dos-pashov-audit-group-none-regnum_exp.sol.
//
// Run offline: forge test --offline -vv
contract FeeCollectorPatchTest is Test {
    bytes32 constant LENDING = keccak256("LENDING");

    /// Same attack, patched FeeCollector: the claim against the fake pool reverts, so no fee
    /// bucket is inflated and nothing gets stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FeeCollector collector = e.collector();
        Token token = e.token();
        assertFalse(collector.isTargetWhitelisted(address(e.fake())), "setup: fake pool not vetted");

        vm.expectRevert(FeeCollector.TargetNotWhitelisted.selector);
        e.run();

        // The claim never credited anything: the books match the balance (both 0).
        assertEq(collector.treasuryOf(address(token)), 0, "treasury not inflated");
        assertEq(token.balanceOf(address(collector)), 0, "nothing stuck in the collector");
        assertEq(e.treasuryBook(), 0, "no 500 RAAC treasury book");
        assertEq(e.stuck(), 0, "no stuck fees recorded");
        assertFalse(e.distributeReverted(), "distribute never failed");
    }

    /// The fake pool is refused even when real fees sit on the collector, and those fees
    /// still pay out: the scenario of the attack, step by step, with the patched contract.
    function test_patched_realFeesStillDistribute() public {
        Token token = new Token();
        FakePool fake = new FakePool();
        FeeCollector collector = new FeeCollector(address(token));

        token.mint(address(this), 100 ether);
        token.approve(address(collector), 100 ether);
        collector.receiveFees(address(token), 100 ether);

        vm.expectRevert(FeeCollector.TargetNotWhitelisted.selector);
        collector.claimNFTUnderlying(address(token), address(fake), 1000 ether, LENDING);
        assertEq(collector.treasuryOf(address(token)), 0, "no phantom treasury book");

        address treasury = makeAddr("treasury");
        collector.distribute(address(token), treasury); // books 0, holds 100: succeeds
        assertEq(token.balanceOf(address(collector)), 100 ether, "real fees untouched");
    }

    /// A whitelisted pool still works end to end: the claim pulls the tokens, books the
    /// treasury share and distribute pays it. Only the fee manager can whitelist.
    function test_patched_whitelistedPoolClaimAndDistribute() public {
        Token token = new Token();
        HonestPool honest = new HonestPool();
        FeeCollector collector = new FeeCollector(address(token));
        assertEq(collector.feeManager(), address(this), "deployer manages the whitelist");

        address stranger = makeAddr("stranger");
        vm.prank(stranger);
        vm.expectRevert(bytes("fee manager"));
        collector.addWhitelistedTarget(stranger);

        collector.addWhitelistedTarget(address(honest));
        token.mint(address(honest), 100 ether);

        assertTrue(collector.claimNFTUnderlying(address(token), address(honest), 100 ether, LENDING), "claim");
        assertEq(token.balanceOf(address(collector)), 100 ether, "100 RAAC arrived");
        assertEq(collector.treasuryOf(address(token)), 50 ether, "treasury booked 50 percent");

        address treasury = makeAddr("treasury");
        collector.distribute(address(token), treasury);
        assertEq(token.balanceOf(treasury), 50 ether, "treasury paid 50 RAAC");
        assertEq(token.balanceOf(address(collector)), 50 ether, "other shares stay for their targets");
    }
}
