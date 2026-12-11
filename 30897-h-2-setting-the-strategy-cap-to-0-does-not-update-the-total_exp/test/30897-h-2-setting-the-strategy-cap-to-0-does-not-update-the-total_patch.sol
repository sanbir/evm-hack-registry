// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): when setOperatorStrategyCap()
// drops an operator's cap to 0 and queues its allocation for an EigenLayer exit, it now
// also calls assetRegistry.decreaseSharesHeldForAsset(allocation) and zeroes the
// operator's allocation. Everything else, including the Exploit, is the vulnerable file.
import "../patch/src/test/30897-h-2-setting-the-strategy-cap-to-0-does-not-update-the-total.sol";

// Patch verification for finding 30897 (H-2, Rio Network): setting a strategy cap to 0
// does not update the shares held. The control (the double commitment happens on the
// original code) is the PoC's own test,
// test/30897-h-2-setting-the-strategy-cap-to-0-does-not-update-the-total_exp.sol.
//
// Run offline: forge test --offline -vv
contract StrategyCapZeroPatchTest is Test {
    uint8 internal constant OPERATOR_ID = 1;
    uint256 internal constant ALLOCATION = 500e18;

    /// Same run, patched registry: the cap-to-0 call removes the exited 500e18 from
    /// sharesHeld, so the Exploit's check that sharesHeld stayed inflated fails and the
    /// run is rolled back. Replaying the same two steps by hand, the user's withdrawal
    /// for the already-exiting shares is refused.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AssetRegistry ar = e.assetRegistry();
        MockDelegationManager dm = e.delegationManager();
        OperatorRegistry registry = e.operatorRegistry();
        Coordinator coord = e.coordinator();

        vm.expectRevert(bytes("sharesHeld should remain inflated (the bug)"));
        e.run();

        // The whole run was rolled back: nothing queued, nothing promised.
        assertEq(ar.getAssetSharesHeld(), ALLOCATION, "sharesHeld back to the baseline");
        assertEq(dm.totalQueuedForWithdrawal(), 0, "no exit queued after the revert");
        assertEq(coord.sharesAlreadyQueuedThisEpoch(), 0, "no withdrawal promised");

        // The same two steps, outside run(): admin zeroes the cap, then the user asks
        // for the same 500e18.
        registry.setOperatorStrategyCap(OPERATOR_ID, 0);
        assertEq(dm.totalQueuedForWithdrawal(), ALLOCATION, "the operator exit is still queued");
        assertEq(ar.getAssetSharesHeld(), 0, "the exiting shares left sharesHeld");
        (, uint256 allocation) = registry.shareDetails(OPERATOR_ID);
        assertEq(allocation, 0, "operator allocation zeroed");

        vm.expectRevert(bytes("INSUFFICIENT_SHARES_FOR_WITHDRAWAL"));
        coord.requestWithdrawal(ALLOCATION);

        uint256 totalCommitted = dm.totalQueuedForWithdrawal() + coord.sharesAlreadyQueuedThisEpoch();
        assertEq(totalCommitted, ALLOCATION, "only the 500e18 that exist are committed to leave");
        console2.log("patched: shares committed to leave", totalCommitted);
    }

    /// With two operators, zeroing one operator's cap removes only its allocation from
    /// sharesHeld. Users can still withdraw the other operator's shares, exactly up to
    /// what is left, and not one share more.
    function test_patched_remainingSharesStillWithdrawable() public {
        MockDelegationManager dm = new MockDelegationManager();
        AssetRegistry ar = new AssetRegistry();
        OperatorDelegator d1 = new OperatorDelegator(address(dm));
        OperatorDelegator d2 = new OperatorDelegator(address(dm));
        OperatorRegistry registry = new OperatorRegistry(address(ar));
        Coordinator coord = new Coordinator(address(ar));

        ar.increaseSharesHeldForAsset(500e18);
        registry.registerOperator(1, address(d1), 1e18, 300e18);
        registry.registerOperator(2, address(d2), 1e18, 200e18);

        registry.setOperatorStrategyCap(1, 0);
        assertEq(dm.totalQueuedForWithdrawal(), 300e18, "operator 1 exit queued");
        assertEq(ar.getAssetSharesHeld(), 200e18, "only operator 2's shares remain held");
        (uint256 cap1, uint256 alloc1) = registry.shareDetails(1);
        (uint256 cap2, uint256 alloc2) = registry.shareDetails(2);
        assertEq(cap1, 0, "operator 1 cap");
        assertEq(alloc1, 0, "operator 1 allocation");
        assertEq(cap2, 1e18, "operator 2 cap untouched");
        assertEq(alloc2, 200e18, "operator 2 allocation untouched");

        assertEq(coord.requestWithdrawal(200e18), 200e18, "user withdraws the remaining shares");
        vm.expectRevert(bytes("INSUFFICIENT_SHARES_FOR_WITHDRAWAL"));
        coord.requestWithdrawal(1);

        // Total committed to leave equals the 500e18 that ever existed.
        assertEq(dm.totalQueuedForWithdrawal() + coord.sharesAlreadyQueuedThisEpoch(), 500e18, "no double count");

        // Re-enabling operator 1 (cap 0 -> >0) does not touch the ledger again.
        registry.setOperatorStrategyCap(1, 1e18);
        assertEq(ar.getAssetSharesHeld(), 200e18, "re-enable leaves sharesHeld alone");
        assertEq(dm.totalQueuedForWithdrawal(), 300e18, "no second exit queued");
    }

    /// A non-zero cap change takes the other branch: no exit, no decrease, and users can
    /// still withdraw the full 500e18 (the patched code behaves like the original here).
    function test_patched_nonZeroCapChangeKeepsShares() public {
        MockDelegationManager dm = new MockDelegationManager();
        AssetRegistry ar = new AssetRegistry();
        OperatorDelegator delegator = new OperatorDelegator(address(dm));
        OperatorRegistry registry = new OperatorRegistry(address(ar));
        Coordinator coord = new Coordinator(address(ar));

        ar.increaseSharesHeldForAsset(500e18);
        registry.registerOperator(1, address(delegator), 1e18, 500e18);

        registry.setOperatorStrategyCap(1, 0.5e18);
        assertEq(dm.totalQueuedForWithdrawal(), 0, "no exit for a non-zero cap");
        assertEq(ar.getAssetSharesHeld(), 500e18, "sharesHeld unchanged");
        (uint256 cap, uint256 allocation) = registry.shareDetails(1);
        assertEq(cap, 0.5e18, "cap updated");
        assertEq(allocation, 500e18, "allocation unchanged");

        assertEq(coord.requestWithdrawal(500e18), 500e18, "full withdrawal accepted");
        vm.expectRevert(bytes("INSUFFICIENT_SHARES_FOR_WITHDRAWAL"));
        coord.requestWithdrawal(1);
    }
}
