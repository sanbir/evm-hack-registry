// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LongShortPairCreator.createLongShortPair
// no longer pulls a prepaid proposer reward into the new pair, the fix UMA shipped in PR 3523
// (commit 32d91ed). Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the run it performs.
import "../patch/src/test/10705-c01-trapped-proposer-reward-openzeppelin-uma-audit-l2-bridge.sol";

// Patch verification for finding 10705 (OpenZeppelin C01, trapped proposer reward).
// The control (the prepaid 100 is trapped on the original code) is the PoC's own test,
// test/10705-c01-trapped-proposer-reward-openzeppelin-uma-audit-l2-bridge_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding10705PatchTest is Test {
    /// Same run, patched creator: no prepaid reward reaches the pair, so nothing is trapped.
    /// The exploit's check that 100 is stuck in the pair fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Collateral collateral = e.collateral();
        OptimisticOracle oracle = e.oracle();
        LongShortPairCreator creator = e.creator();

        vm.expectRevert(bytes("prepaid stuck"));
        e.run();

        // The run was rolled back: the deployer keeps its 200, nothing sits in the oracle.
        assertEq(collateral.balanceOf(address(e)), 200 ether, "deployer keeps its 200");
        assertEq(collateral.balanceOf(address(oracle)), 0, "oracle holds nothing");

        // The same steps outside the exploit's assertions: create, expire, claim.
        vm.startPrank(address(e));
        LongShortPair pair = creator.createLongShortPair();
        assertEq(collateral.balanceOf(address(pair)), 0, "creation pulls nothing into the pair");
        assertEq(collateral.balanceOf(address(e)), 200 ether, "deployer not charged at creation");
        collateral.approve(address(pair), 100 ether);
        pair.expire();
        uint256 paid = oracle.claim(address(e));
        vm.stopPrank();

        assertEq(paid, 100 ether, "proposer paid the one reward");
        assertEq(collateral.balanceOf(address(pair)), 0, "nothing trapped in the pair");
        assertEq(collateral.balanceOf(address(e)), 200 ether, "100 out on expire, 100 back as reward");
        assertEq(oracle.claim(address(e)), 0, "no second reward");
        console2.log("patched pair balance after expire + claim");
        console2.log(collateral.balanceOf(address(pair)));
    }

    /// The creator still deploys working pairs: the deployer pays nothing at creation, the
    /// expirer funds the reward exactly once, and a zero-reward pair works too.
    function test_patched_createExpireClaimStillWorks() public {
        Collateral collateral = new Collateral();
        OptimisticOracle oracle = new OptimisticOracle(collateral);
        LongShortPairCreator creator = new LongShortPairCreator(collateral, oracle, 100 ether);

        address deployer = address(0xD3);
        address expirer = address(0xE4);
        address proposer = address(0xF5);
        collateral.mint(deployer, 50 ether);
        collateral.mint(expirer, 100 ether);

        // No approval needed to create: the deployer is not charged.
        vm.prank(deployer);
        LongShortPair pair = creator.createLongShortPair();
        assertEq(pair.proposerReward(), 100 ether, "reward configured");
        assertEq(address(pair.collateralToken()), address(collateral), "collateral wired");
        assertEq(address(pair.optimisticOracle()), address(oracle), "oracle wired");
        assertEq(collateral.balanceOf(deployer), 50 ether, "deployer balance unchanged");
        assertEq(collateral.balanceOf(address(pair)), 0, "pair empty after creation");

        vm.startPrank(expirer);
        collateral.approve(address(pair), 100 ether);
        pair.expire();
        vm.stopPrank();
        assertEq(oracle.storedReward(), 100 ether, "oracle got the reward");
        assertEq(collateral.balanceOf(address(oracle)), 100 ether, "reward held by the oracle");
        assertEq(collateral.balanceOf(expirer), 0, "expirer paid it once");
        assertEq(collateral.balanceOf(address(pair)), 0, "pair forwards everything");

        assertEq(oracle.claim(proposer), 100 ether, "proposer claims 100");
        assertEq(collateral.balanceOf(proposer), 100 ether, "proposer received 100");

        // Zero reward: creation and expiry need no collateral at all.
        LongShortPairCreator freeCreator = new LongShortPairCreator(collateral, oracle, 0);
        LongShortPair freePair = freeCreator.createLongShortPair();
        freePair.expire();
        assertEq(oracle.storedReward(), 0, "zero reward requested");
        assertEq(collateral.balanceOf(address(freePair)), 0, "zero-reward pair empty");
    }
}
