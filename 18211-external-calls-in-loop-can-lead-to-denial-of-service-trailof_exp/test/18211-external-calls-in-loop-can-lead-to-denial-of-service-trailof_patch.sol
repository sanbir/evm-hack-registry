// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AaveStrategy.safeApproveAllTokens
// skips and reports an asset whose approve reverts instead of reverting the whole loop, and
// the governor can remove an asset (Origin's removePToken, PR #388). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/18211-external-calls-in-loop-can-lead-to-denial-of-service-trailof.sol";

/// Test-only asset that records the allowance it was given, like an ERC20.
contract RecordingAsset is IApprover {
    mapping(address => mapping(address => uint256)) public allowance;
    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }
}

// Patch verification for finding 18211 (external calls in an unbounded loop, TOB-OUSD-020).
// The control (the approval loop is trapped on the original code) is the PoC's own test,
// test/18211-external-calls-in-loop-can-lead-to-denial-of-service-trailof_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding18211PatchTest is Test {
    event ApprovalFailed(address indexed asset);
    event AssetRemoved(address indexed asset);

    /// Same run, patched strategy: safeApproveAllTokens no longer reverts on the paused
    /// asset, so the exploit's check that the call was trapped fails.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        vm.expectRevert(bytes("unbounded loop remained callable"));
        exploit.run();

        // The same state the exploit builds (one healthy, one paused asset): the
        // administrative call now succeeds and reports the paused asset.
        AaveStrategy strategy = new AaveStrategy();
        FailingAsset healthy = new FailingAsset(false);
        FailingAsset paused = new FailingAsset(true);
        strategy.addAsset(address(healthy));
        strategy.addAsset(address(paused));

        vm.expectEmit(true, false, false, false, address(strategy));
        emit ApprovalFailed(address(paused));
        (bool ok,) = address(strategy).call(abi.encodeWithSignature("safeApproveAllTokens()"));
        assertTrue(ok, "safeApproveAllTokens stays callable with a paused asset");
        assertEq(strategy.assetsMapped(1), address(paused), "list unchanged");
    }

    /// Honest flow: every working asset around a paused one is approved, and only the
    /// paused one is reported.
    function test_patched_approvesEveryWorkingAsset() public {
        AaveStrategy strategy = new AaveStrategy();
        RecordingAsset a = new RecordingAsset();
        FailingAsset paused = new FailingAsset(true);
        RecordingAsset b = new RecordingAsset();
        strategy.addAsset(address(a));
        strategy.addAsset(address(paused));
        strategy.addAsset(address(b));

        vm.recordLogs();
        strategy.safeApproveAllTokens();
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertEq(a.allowance(address(strategy), address(strategy)), type(uint256).max, "asset before the paused one approved");
        assertEq(b.allowance(address(strategy), address(strategy)), type(uint256).max, "asset after the paused one approved");
        assertEq(logs.length, 1, "one failure reported");
        assertEq(logs[0].topics[0], keccak256("ApprovalFailed(address)"), "ApprovalFailed");
        assertEq(address(uint160(uint256(logs[0].topics[1]))), address(paused), "the paused asset");

        // With no failing asset nothing is reported.
        AaveStrategy clean = new AaveStrategy();
        clean.addAsset(address(a));
        vm.recordLogs();
        clean.safeApproveAllTokens();
        assertEq(vm.getRecordedLogs().length, 0, "no failures");
        assertEq(a.allowance(address(clean), address(clean)), type(uint256).max, "approved");
    }

    /// The governor can shrink the list (swap-and-pop), others cannot.
    function test_patched_governorCanRemoveAssets() public {
        AaveStrategy strategy = new AaveStrategy();
        assertEq(strategy.governor(), address(this), "deployer is governor");
        address x = address(new RecordingAsset());
        address y = address(new FailingAsset(true));
        address z = address(new RecordingAsset());
        strategy.addAsset(x);
        strategy.addAsset(y);
        strategy.addAsset(z);

        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("Caller is not the Governor"));
        strategy.removeAsset(1);

        vm.expectRevert(bytes("Invalid index"));
        strategy.removeAsset(3);

        vm.expectEmit(true, false, false, false, address(strategy));
        emit AssetRemoved(y);
        strategy.removeAsset(1);
        assertEq(strategy.assetsMapped(0), x, "first kept");
        assertEq(strategy.assetsMapped(1), z, "last moved into the gap");
        vm.expectRevert();
        strategy.assetsMapped(2);

        strategy.removeAsset(1); // remove the last element
        assertEq(strategy.assetsMapped(0), x, "only x left");
        vm.expectRevert();
        strategy.assetsMapped(1);

        vm.recordLogs();
        strategy.safeApproveAllTokens();
        assertEq(vm.getRecordedLogs().length, 0, "no failing asset left");
    }
}
