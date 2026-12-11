// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Minter.updatePeriod() now
// sets `lastMintedPeriod = currentPeriod` after minting, the fix Pashov Audit Group
// recommended for KittenSwap finding C-02. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/58206-c-02-lack-of-lastmintedperiod-update-allows-unlimited-mintin.sol";

// Patch verification for finding 58206 (missing lastMintedPeriod update in Minter).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58206-c-02-lack-of-lastmintedperiod-update-allows-unlimited-mintin_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58206PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant REBASE = address(0xBEEF);
    address internal constant VOTER = address(0xCAFE);

    // Minter storage: slot 0 = lastMintedPeriod, slot 1 = periodNow (immutables use no slots).
    bytes32 internal constant PERIOD_NOW_SLOT = bytes32(uint256(1));

    /// Same attack, patched Minter: only the first of the 10 updatePeriod() calls mints,
    /// so the PoC's harm check ("minting not unbounded") fails and nothing is over-minted.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Kitten kitten = exploit.kitten();
        Minter minter = exploit.vuln();
        assertEq(kitten.totalSupply(), 0, "setup: nothing minted");

        vm.expectRevert(bytes("minting not unbounded"));
        exploit.run();

        // The revert rolls back the whole run; nothing reaches the harm probe.
        assertEq(kitten.totalSupply(), 0, "no supply created by the attack");
        assertEq(kitten.balanceOf(SINK), 0, "no excess minted to the sink");
        assertEq(exploit.excessMinted(), 0, "no excess recorded");

        // Outside the reverting harness: 10 calls in one period mint exactly one period.
        for (uint256 i; i < 10; i++) {
            minter.updatePeriod();
        }
        assertEq(kitten.totalSupply(), 200e18, "10 calls mint one period only");
        assertEq(kitten.balanceOf(REBASE), 100e18, "rebaseReward got one emission");
        assertEq(kitten.balanceOf(VOTER), 100e18, "voter got one emission");
        assertEq(minter.lastMintedPeriod(), 1, "period recorded");
    }

    /// The Minter still does its job: each new period mints the weekly emission once,
    /// to both recipients.
    function test_patched_mintsOncePerPeriod() public {
        Kitten kitten = new Kitten();
        Minter minter = new Minter(kitten, REBASE, VOTER);
        kitten.setMinter(address(minter));

        minter.updatePeriod();
        assertEq(kitten.totalSupply(), 200e18, "period 1 minted");
        minter.updatePeriod();
        assertEq(kitten.totalSupply(), 200e18, "period 1 not minted twice");

        // Move to period 2 (the PoC's getPeriod() reads periodNow).
        vm.store(address(minter), PERIOD_NOW_SLOT, bytes32(uint256(2)));
        assertEq(minter.getPeriod(), 2, "now period 2");

        minter.updatePeriod();
        assertEq(kitten.totalSupply(), 400e18, "period 2 minted");
        assertEq(minter.lastMintedPeriod(), 2, "period 2 recorded");
        minter.updatePeriod();
        assertEq(kitten.totalSupply(), 400e18, "period 2 not minted twice");
        assertEq(kitten.balanceOf(REBASE), 200e18, "rebaseReward: two emissions");
        assertEq(kitten.balanceOf(VOTER), 200e18, "voter: two emissions");
    }
}
