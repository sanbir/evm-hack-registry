// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// Patched copy of the PoC contracts: the pool's beforeTokenTransfer hook (which
// GiantLP calls on every transfer) rejects the pool itself as recipient, so the
// pool cannot become a self-shareholder. GiantLPFixed and the Exploit driver are
// unchanged.
import "../patch/src/test/43026-h-02-rewards-of-giantmevandfeespool-can-be-locked-for-all-us.sol";

// Patch verification for finding 43026 (H-02): GiantLP transfers into
// GiantMevAndFeesPool lock a slice of MEV/fee rewards.
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43026-h-02-rewards-of-giantmevandfeespool-can-be-locked-for-all-us_exp.sol.
//
// Run offline: forge test --offline -vv
contract GiantMevRewardLockPatchTest is Test {
    uint256 internal constant VICTIM_LP = 60 ether;
    uint256 internal constant ATTACKER_LP = 40 ether;
    uint256 internal constant REWARDS = 100 ether;

    /// Same attack, patched pool hook: the transfer into the pool reverts, so no
    /// reward ETH is locked and the exploit records no harm.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(e), REWARDS);
        vm.expectRevert(bytes("GiantMevAndFeesPool: cannot hold own LP"));
        e.run();

        assertEq(e.lockedAmount(), 0, "no ETH recorded as locked");
        assertEq(e.sinkMarkerBalance(), 0, "SINK marker stays empty");
        assertEq(e.victimReceived(), 0, "run rolled back before claims");
        assertEq(e.poolAddr(), address(0), "pool deploy rolled back with run()");
    }

    /// Honest flow still works: LP can move between holders, rewards split by
    /// LP balance, and a transfer into the pool is rejected.
    function test_patched_honestDepositsTransfersAndClaimsStillWork() public {
        GiantMevAndFeesPool pool = new GiantMevAndFeesPool();
        GiantLP lp = pool.lpTokenETH();
        LPHolder victim = new LPHolder();
        LPHolder other = new LPHolder();

        pool.depositMintLP(address(victim), VICTIM_LP);
        pool.depositMintLP(address(other), ATTACKER_LP);

        vm.expectRevert(bytes("GiantMevAndFeesPool: cannot hold own LP"));
        other.doTransfer(lp, address(pool), ATTACKER_LP);
        assertEq(lp.balanceOf(address(pool)), 0, "pool never self-holds LP");
        assertEq(lp.balanceOf(address(other)), ATTACKER_LP, "holder keeps LP after rejected transfer");

        other.doTransfer(lp, address(victim), 10 ether);
        assertEq(lp.balanceOf(address(victim)), 70 ether, "user-to-user transfer credited");
        assertEq(lp.balanceOf(address(other)), 30 ether, "user-to-user transfer debited");

        vm.deal(address(this), REWARDS);
        (bool ok,) = payable(address(pool)).call{value: REWARDS}("");
        require(ok, "seed rewards");

        victim.doClaim(pool);
        other.doClaim(pool);

        assertEq(address(victim).balance, 70 ether, "victim claims 70% after the transfer");
        assertEq(address(other).balance, 30 ether, "other holder claims 30%");
        assertEq(address(pool).balance, 0, "no reward ETH left locked");
        assertEq(lp.totalSupply(), VICTIM_LP + ATTACKER_LP, "totalSupply unchanged");
    }
}
