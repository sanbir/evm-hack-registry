// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LendingPool prices every
// mint, burn and redemption against a virtual offset of at least 1000 wei, the virtual
// shares approach MixBytes recommended. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs (it still passes virtualShares = 0).
import "../patch/src/test/49433-inflation-attack-mixbytes-none-liquorice-markdown.sol";

// Patch verification for finding 49433 (Liquorice inflation attack, MixBytes).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/49433-inflation-attack-mixbytes-none-liquorice-markdown_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49433PatchTest is Test {
    uint256 constant STEPS = 67;
    uint256 constant VICTIM_DEPOSIT = 293 ether;

    /// Same attack, patched pool: the 67 rounds no longer leave the attacker holding a
    /// single 147 DAI share, the victim is minted fair shares, and the attacker's
    /// withdrawAll returns less than it put in, so `profit = balance - start` underflows
    /// and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Dai dai = e.dai();
        LendingPool pool = e.pool();
        address victim = address(e.victim());

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        // Nothing moved: the victim keeps 293 DAI, the attacker has its 300 DAI and no gain.
        assertEq(dai.balanceOf(victim), VICTIM_DEPOSIT, "victim keeps 293 DAI");
        assertEq(dai.balanceOf(address(e)), 300 ether, "attacker gains nothing");
        assertEq(e.profit(), 0, "no profit recorded");
        assertEq(pool.totalSupply(), 0, "pool still empty");
        assertEq(dai.balanceOf(address(pool)), 0, "pool holds no DAI");
    }

    /// The same sequence run step by step from this contract (no PoC asserts), so the
    /// numbers are visible: after 67 rounds the attacker holds ~1.46e20 shares instead
    /// of 1, the victim's 293 DAI mints ~290.17e18 shares, and the attacker ends below
    /// its starting balance.
    function test_patched_sameRoundsGiveVictimFairShares() public {
        Dai dai = new Dai();
        LendingPool pool = new LendingPool(dai, 0); // same constructor argument as the Exploit
        Victim victim = new Victim();
        dai.mint(address(this), 300 ether);
        dai.mint(address(victim), VICTIM_DEPOSIT);
        dai.approve(address(pool), type(uint256).max);
        uint256 start = dai.balanceOf(address(this));

        pool.supply(1);
        pool.borrow(1);
        for (uint256 i = 0; i < STEPS; ++i) {
            uint256 oldDeposits = pool.totalDeposits();
            pool.supply(2 * oldDeposits - 1);
            pool.withdraw(oldDeposits);
        }
        uint256 attackerShares = pool.balanceOf(address(this));
        emit log_named_uint("totalDeposits after 67 rounds", pool.totalDeposits());
        emit log_named_uint("attacker shares after 67 rounds", attackerShares);
        assertEq(pool.totalDeposits(), 147573952589676412929, "same deposits as the vulnerable run");
        assertGt(attackerShares, 1e20, "attacker holds ~1.46e20 shares, not 1");

        victim.deposit(pool, dai, VICTIM_DEPOSIT);
        uint256 victimShares = pool.balanceOf(address(victim));
        emit log_named_uint("victim shares", victimShares);
        assertGt(victimShares, 290 ether, "victim receives ~290 shares, not 1");

        uint256 assets = pool.withdrawAll();
        uint256 end = dai.balanceOf(address(this));
        emit log_named_uint("attacker withdrawAll", assets);
        emit log_named_uint("attacker end balance", end);
        assertLt(end, start, "attacker ends below its 300 DAI");
        // Everything the attacker did not take still backs the victim's shares.
        assertGe(pool.totalDeposits(), VICTIM_DEPOSIT, "victim's 293 DAI still in the pool");
    }

    /// Honest users: supply, interest via borrow, partial withdraw and withdrawAll all
    /// pay out the expected amounts (within the 1000 wei of virtual dust).
    function test_patched_supplyAndWithdrawStillWork() public {
        Dai dai = new Dai();
        LendingPool pool = new LendingPool(dai, 0);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        dai.mint(alice, 100 ether);
        dai.mint(bob, 55 ether);
        dai.mint(address(this), 10 ether);
        vm.prank(alice);
        dai.approve(address(pool), type(uint256).max);
        vm.prank(bob);
        dai.approve(address(pool), type(uint256).max);
        dai.approve(address(pool), type(uint256).max);

        vm.prank(alice);
        assertEq(pool.supply(100 ether), 100 ether, "first supply mints 1:1");
        pool.borrow(10 ether); // 10 DAI of interest for Alice: 100 shares back 110 DAI
        vm.prank(bob);
        uint256 bobShares = pool.supply(55 ether);
        assertApproxEqAbs(bobShares, 50 ether, 1000, "bob gets 50 shares at 1.1 DAI per share");

        vm.prank(alice);
        uint256 burned = pool.withdraw(11 ether);
        assertApproxEqAbs(burned, 10 ether, 1000, "11 DAI burns 10 shares");
        assertEq(dai.balanceOf(alice), 11 ether, "alice received 11 DAI");

        vm.prank(alice);
        uint256 aliceOut = pool.withdrawAll();
        assertApproxEqAbs(aliceOut, 99 ether, 1000, "alice's last 90 shares pay 99 DAI");
        vm.prank(bob);
        uint256 bobOut = pool.withdrawAll();
        assertApproxEqAbs(bobOut, 55 ether, 1000, "bob gets his 55 DAI back");
        assertLe(pool.totalDeposits(), 1000, "only virtual-share dust is left");
    }
}
