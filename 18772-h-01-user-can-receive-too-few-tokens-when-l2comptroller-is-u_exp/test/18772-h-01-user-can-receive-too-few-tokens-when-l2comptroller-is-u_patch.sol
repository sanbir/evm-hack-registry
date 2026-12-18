// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): L2Comptroller.buyBackFromL1
// reverts with DecreasingBurntAmount when a message carries a smaller cumulative burnt
// amount than the one already recorded, the fix dHEDGE shipped in buyback-contract PR #17.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/18772-h-01-user-can-receive-too-few-tokens-when-l2comptroller-is-u.sol";

// Patch verification for finding 18772 (H-01, out-of-order replay under-credits a depositor).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/18772-h-01-user-can-receive-too-few-tokens-when-l2comptroller-is-u_exp.sol.
//
// Run offline: forge test --offline -vv
contract Dhedge18772PatchTest is Test {
    /// Same attack, patched comptroller: the replay of the earlier (1e18) message after the
    /// later (2e18) one reverts, so the recorded credit can never be lowered.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Depositor victim = e.victim();
        L2Comptroller comptroller = e.comptroller();
        MockERC20 mty = e.tokenToBuy();

        vm.expectRevert(
            abi.encodeWithSelector(L2Comptroller.DecreasingBurntAmount.selector, address(victim), 2 ether, 1 ether)
        );
        e.run();

        // The whole run is rolled back: no credit was lowered, nothing was paid short.
        assertEq(comptroller.l1BurntAmountOf(address(victim)), 0, "no credit written");
        assertEq(comptroller.claimedAmountOf(address(victim)), 0, "nothing claimed");
        assertEq(mty.balanceOf(address(victim)), 0, "victim not short-paid");
    }

    /// The same two replays issued as separate transactions (the realistic Bedrock case): the
    /// later 2e18 message records 2e18, the stale 1e18 replay reverts and leaves 2e18 in place,
    /// so once the pool is funded the depositor claims the full 2e18 they burnt.
    function test_patched_outOfOrderReplayKeepsFullCredit() public {
        MockERC20 mta = new MockERC20("Meta (MTA)", "MTA");
        MockERC20 mty = new MockERC20("Toros (MTy)", "MTy");
        L2Comptroller comptroller = new L2Comptroller(mta, mty);
        Depositor victim = new Depositor();

        comptroller.buyBackFromL1(address(victim), address(victim), 2 ether);
        assertEq(comptroller.l1BurntAmountOf(address(victim)), 2 ether, "later message recorded");

        vm.expectRevert(
            abi.encodeWithSelector(L2Comptroller.DecreasingBurntAmount.selector, address(victim), 2 ether, 1 ether)
        );
        comptroller.buyBackFromL1(address(victim), address(victim), 1 ether);
        assertEq(comptroller.l1BurntAmountOf(address(victim)), 2 ether, "credit not lowered");

        mty.mint(address(comptroller), 10 ether);
        victim.claim(comptroller);

        assertEq(mty.balanceOf(address(victim)), 2 ether, "victim receives full 2e18");
        assertEq(mty.balanceOf(address(comptroller)), 8 ether, "only the owed 2e18 left the pool");
        assertEq(comptroller.claimedAmountOf(address(victim)), 2 ether, "claim recorded");
    }

    /// Honest flow still works: in-order messages credit monotonically (empty pool), a later
    /// message with a funded pool pays the difference immediately, and claimAll pays the rest.
    function test_patched_inOrderBuyBacksAndClaimsWork() public {
        MockERC20 mta = new MockERC20("Meta (MTA)", "MTA");
        MockERC20 mty = new MockERC20("Toros (MTy)", "MTy");
        L2Comptroller comptroller = new L2Comptroller(mta, mty);
        Depositor user = new Depositor();

        // Pool empty: both in-order messages only record credit.
        comptroller.buyBackFromL1(address(user), address(user), 1 ether);
        comptroller.buyBackFromL1(address(user), address(user), 2 ether);
        assertEq(comptroller.l1BurntAmountOf(address(user)), 2 ether, "in-order credit");

        // Pool funded: the user claims what is owed so far.
        mty.mint(address(comptroller), 10 ether);
        user.claim(comptroller);
        assertEq(mty.balanceOf(address(user)), 2 ether, "claimed 2e18");

        // A third deposit (cumulative 5e18) arrives with a funded pool: paid on delivery.
        comptroller.buyBackFromL1(address(user), address(user), 5 ether);
        assertEq(comptroller.l1BurntAmountOf(address(user)), 5 ether, "cumulative credit");
        assertEq(comptroller.claimedAmountOf(address(user)), 5 ether, "fully claimed");
        assertEq(mty.balanceOf(address(user)), 5 ether, "user holds 5e18");
        assertEq(mty.balanceOf(address(comptroller)), 5 ether, "pool paid exactly 5e18");
    }
}
