// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakingManager.receive()
// no longer calls stake(). Native HYPE sent to the manager is accepted and kept, as in
// Kinetiq's deployed StakingManager (receive() external payable {}). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58555-h-03-mishandling-of-receiving-hype-in-the-stakingmanager-use.sol";

// Patch verification for finding 58555 (Kinetiq [H-03], receive() re-stakes Core HYPE).
// The control (the bug on the original code) is the PoC's own test,
// test/58555-h-03-mishandling-of-receiving-hype-in-the-stakingmanager-use_exp.sol.
//
// Run offline: forge test --offline -vv
contract KinetiqHypeReceivePatchTest is Test {
    /// Same run, patched manager: Core's returned HYPE stays on the manager, so the
    /// run's check that it was re-staked fails and the whole run is rolled back. The
    /// same sequence replayed step by step then lets the user confirm the withdrawal.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SystemCore system = e.system();
        StakingManager manager = e.manager();
        User user = e.user();
        vm.deal(address(this), 10 ether);

        vm.expectRevert(bytes("HYPE should have been re-staked"));
        e.run{value: 1 ether}();

        // Rolled back: nothing staked, nothing minted to the system address.
        assertEq(manager.totalShares(), 0, "no kHYPE minted");
        assertEq(manager.totalStaked(), 0, "nothing staked");
        assertEq(manager.shares(address(system)), 0, "no spurious system kHYPE");
        assertEq(address(e).balance, 0, "1 ETH returned with the revert");

        // The same steps the exploit performs, one by one, on the patched manager.
        user.doStake{value: 1 ether}();
        assertEq(address(manager).balance, 0, "stake forwarded to Core");
        assertEq(address(system).balance, 1 ether, "Core holds the stake");
        user.doQueue(1 ether);
        system.pushTo(address(manager), 1 ether);

        // The harm does not happen: the HYPE sits on the manager, no kHYPE is minted
        // to the system address and totalStaked is not counted twice.
        assertEq(manager.receiveHits(), 1, "receive fired once");
        assertEq(address(manager).balance, 1 ether, "Core return kept for the withdrawal");
        assertEq(address(system).balance, 0, "not re-forwarded to Core");
        assertEq(manager.shares(address(system)), 0, "no spurious system kHYPE");
        assertEq(manager.totalShares(), 0, "kHYPE supply not inflated");
        assertEq(manager.totalStaked(), 1 ether, "totalStaked not inflated");

        // The user can exit and gets the 1 HYPE back.
        assertTrue(user.tryConfirm(), "confirmWithdrawal succeeds");
        assertEq(address(user).balance, 1 ether, "user recovered 1 HYPE");
        assertEq(manager.pendingWithdraw(address(user)), 0, "nothing pending");
        assertEq(manager.totalStaked(), 0, "accounting back to zero");
        assertEq(address(manager).balance, 0, "manager paid out");
        console2.log("patched: user recovered (wei)", address(user).balance);
    }

    /// Honest users still stake, queue and confirm through the patched manager, and
    /// rewards pushed by Core are held without minting kHYPE (no ratio inflation).
    function test_patched_stakeWithdrawAndCoreRewardsHeld() public {
        SystemCore system = new SystemCore();
        StakingManager mgr = new StakingManager(address(system));
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        vm.deal(alice, 3 ether);
        vm.deal(bob, 3 ether);

        // Two deposits through stake(): 1:1 kHYPE, HYPE forwarded to Core.
        vm.prank(alice);
        mgr.stake{value: 3 ether}();
        vm.prank(bob);
        mgr.stake{value: 2 ether}();
        assertEq(mgr.shares(alice), 3 ether, "alice kHYPE");
        assertEq(mgr.shares(bob), 2 ether, "bob kHYPE");
        assertEq(mgr.totalStaked(), 5 ether, "staked");
        assertEq(address(system).balance, 5 ether, "Core holds the deposits");
        assertEq(mgr.exchangeRatio(), 1e18, "ratio 1.0");

        // Alice withdraws 2; Core returns 2 HYPE plus a 0.5 HYPE reward.
        vm.prank(alice);
        mgr.queueWithdrawal(2 ether);
        system.pushTo(address(mgr), 2.5 ether);
        assertEq(address(mgr).balance, 2.5 ether, "Core return and reward held");
        assertEq(mgr.shares(address(system)), 0, "no kHYPE minted to Core");
        assertEq(mgr.totalShares(), 3 ether, "supply unchanged by the credit");

        vm.prank(alice);
        mgr.confirmWithdrawal();
        assertEq(alice.balance, 2 ether, "alice paid 2 HYPE");
        assertEq(mgr.pendingWithdraw(alice), 0, "alice settled");
        assertEq(mgr.totalStaked(), 3 ether, "staked after withdrawal");
        assertEq(mgr.exchangeRatio(), 1e18, "ratio not inflated");

        // stake() is unchanged: a new deposit still mints and forwards.
        vm.prank(bob);
        mgr.stake{value: 1 ether}();
        assertEq(mgr.shares(bob), 3 ether, "bob kHYPE after second deposit");
        assertEq(mgr.totalShares(), 4 ether, "1 alice + 3 bob");
        assertEq(mgr.totalStaked(), 4 ether, "staked follows deposits only");
        assertEq(address(system).balance, 3.5 ether, "5 - 2.5 pushed + 1 forwarded");
        assertEq(address(mgr).balance, 0.5 ether, "reward stays on the manager");
    }
}
