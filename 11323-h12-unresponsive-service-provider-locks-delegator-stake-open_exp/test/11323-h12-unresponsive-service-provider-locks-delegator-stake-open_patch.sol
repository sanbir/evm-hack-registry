// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DelegateManager11323.claimRewardsFor
// is callable by anyone for any service provider and processes the claim (Audius PR #556 made
// claimRewards(address _serviceProvider) permissionless), and undelegateStake settles a pending
// claim through it instead of reverting. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/11323-h12-unresponsive-service-provider-locks-delegator-stake-open.sol";

// Patch verification for finding 11323 (Audius: an unresponsive service provider locks
// delegator stake). The control (the 1000 AUDIO stays locked on the original code) is the
// PoC's own test, test/11323-h12-unresponsive-service-provider-locks-delegator-stake-open_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding11323PatchTest is Test {
    address constant SP = address(uint160(0x2222));

    /// Same run, patched manager: undelegateStake settles the provider's pending claim and pays
    /// the 1000 back, so the exploit's check that undelegate reverted fails and the run is
    /// rolled back. Replaying the same calls without the run's assertions returns the 1000.
    function test_patched_exploitBlocked() public {
        vm.roll(100);
        Exploit e = new Exploit();
        Audio11323 token = e.token();
        DelegateManager11323 mgr = e.mgr();
        ClaimsManager11323 claims = e.claims();
        assertTrue(claims.claimPending(SP), "claim pending before the run");

        vm.expectRevert(bytes("undelegate should revert"));
        e.run();

        // The run was rolled back: nothing was deposited, nothing is locked.
        assertEq(token.balanceOf(address(mgr)), 0, "manager holds nothing");

        // The same three calls the exploit makes: mint 1000, delegate, undelegate.
        uint256 locked = e.LOCKED();
        token.mint(address(e), locked);
        vm.prank(address(e));
        mgr.delegate(locked);
        assertEq(token.balanceOf(address(mgr)), 1000 ether, "1000 deposited");
        vm.prank(address(e));
        uint256 got = mgr.undelegateStake();

        assertEq(got, 1000 ether, "undelegate returns 1000");
        assertEq(token.balanceOf(address(e)), 1000 ether, "delegator gets its 1000 back");
        assertEq(token.balanceOf(address(mgr)), 0, "nothing left locked in the manager");
        assertFalse(claims.claimPending(SP), "claim settled by the exit");
        assertEq(e.staking().lastClaimedFor(SP), 100, "claim recorded at block 100");
        console2.log("delegator balance after undelegate (wei)", token.balanceOf(address(e)));
        console2.log("manager balance after undelegate (wei)", token.balanceOf(address(mgr)));
    }

    /// Anyone, not only the provider, can move the provider's claim forward; afterwards the exit
    /// does not process it again. The lockup and the pending-request checks still hold.
    function test_patched_anyoneClaimsForProviderAndChecksStillHold() public {
        vm.roll(40);
        Exploit e = new Exploit();
        Audio11323 token = e.token();
        DelegateManager11323 mgr = e.mgr();
        ClaimsManager11323 claims = e.claims();
        address delegator = makeAddr("delegator");
        address stranger = makeAddr("stranger");

        // No request yet: undelegate is still rejected.
        vm.prank(delegator);
        vm.expectRevert(bytes("Pending lockup expected"));
        mgr.undelegateStake();

        token.mint(delegator, 1000 ether);
        vm.prank(delegator);
        mgr.delegate(1000 ether);

        // Block 40 is before the lockup expiry (block 50): the exit is still refused.
        vm.prank(delegator);
        vm.expectRevert(bytes("Lockup must be expired"));
        mgr.undelegateStake();
        assertEq(token.balanceOf(address(mgr)), 1000 ether, "stake still locked during lockup");

        // A third party claims for the unresponsive provider at block 90.
        vm.roll(90);
        assertTrue(claims.claimPending(SP), "claim pending");
        vm.prank(stranger);
        mgr.claimRewardsFor(SP);
        assertFalse(claims.claimPending(SP), "stranger settled the claim");
        assertEq(e.staking().lastClaimedFor(SP), 90, "claim recorded at block 90");
        assertEq(token.balanceOf(stranger), 0, "claimer receives nothing");

        // At block 100 the delegator exits; no claim is pending, so none is processed again.
        vm.roll(100);
        vm.prank(delegator);
        uint256 got = mgr.undelegateStake();
        assertEq(got, 1000 ether, "exit amount");
        assertEq(token.balanceOf(delegator), 1000 ether, "delegator paid");
        assertEq(token.balanceOf(address(mgr)), 0, "manager empty");
        assertEq(e.staking().lastClaimedFor(SP), 90, "no second claim on exit");
    }
}
