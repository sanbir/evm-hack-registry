// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MasterChef.withdrawLP
// rejects amounts above int128.max with SafeCast, the conversion check Halborn
// recommended and Entangle shipped. Everything else is byte-for-byte the
// vulnerable file, including MasterChefFixed, the Exploit, and the attack it runs.
import "../patch/src/test/51368-unsafe-casting-leads-to-overflowunderflow-halborn-entangle-l.sol";

// Patch verification for finding 51368 (unsafe uint256 to int128 cast in withdrawLP).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/51368-unsafe-casting-leads-to-overflowunderflow-halborn-entangle-l_exp.sol.
//
// Run offline: forge test --offline -vv
contract UnsafeCastPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched chef: withdrawLP(uint256.max) reverts at the SafeCast
    /// bound, so run() never pays out the other depositor's 1000 ether.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        vm.expectRevert(bytes("SafeCast"));
        exp.run();

        // run() deploys the chef inside the same call, so the revert rolls that
        // setup back. Replay the same deposits and the same withdrawLP argument
        // against a patched chef that stays live, and check the victim LP.
        ERC20Mini lp = new ERC20Mini("LP");
        MasterChef chef = new MasterChef(lp);
        LpDepositor victim = new LpDepositor();

        lp.mint(address(this), 1 ether);
        lp.mint(address(victim), 1000 ether);
        lp.approve(address(chef), 1 ether);
        chef.deposit(1 ether);
        victim.deposit(chef, lp, 1000 ether);

        vm.expectRevert(bytes("SafeCast"));
        chef.withdrawLP(type(uint256).max, address(this));

        assertEq(chef.totalLp(), 1001 ether, "chef still holds both deposits");
        assertEq(lp.balanceOf(address(chef)), 1001 ether, "LP tokens still in the chef");
        assertEq(chef.deposits(address(victim)), 1000 ether, "victim deposit intact");
        assertEq(lp.balanceOf(address(victim)), 0, "victim LP still staked");
        assertEq(lp.balanceOf(address(this)), 0, "caller withdrew nothing");
        assertEq(lp.balanceOf(SINK), 0, "sink received nothing");
        assertEq(chef.lastCast(), 0, "cast never stored");
    }

    /// An honest depositor can still withdraw their own LP through withdrawLP.
    function test_patched_honestWithdrawReturnsOwnLp() public {
        ERC20Mini lp = new ERC20Mini("LP");
        MasterChef chef = new MasterChef(lp);
        LpDepositor victim = new LpDepositor();

        lp.mint(address(this), 5 ether);
        lp.mint(address(victim), 1000 ether);
        lp.approve(address(chef), 5 ether);
        chef.deposit(5 ether);
        victim.deposit(chef, lp, 1000 ether);

        chef.withdrawLP(2 ether, address(this));

        assertEq(lp.balanceOf(address(this)), 2 ether, "honest withdraw paid 2 ether");
        assertEq(chef.deposits(address(this)), 3 ether, "remaining deposit 3 ether");
        assertEq(chef.totalLp(), 1003 ether, "pool reduced by the 2 ether withdrawn");
        assertEq(chef.deposits(address(victim)), 1000 ether, "victim deposit untouched");
        assertEq(lp.balanceOf(address(chef)), 1003 ether, "chef still holds the rest");
        assertEq(chef.lastCast(), int256(2 ether), "safe cast stored the requested amount");
    }
}
