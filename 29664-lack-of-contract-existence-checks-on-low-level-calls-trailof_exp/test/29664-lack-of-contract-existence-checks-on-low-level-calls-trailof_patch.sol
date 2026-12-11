// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the wallet's unverified
// delegatecall helper is replaced by a verified functionDelegateCall that, like
// OpenZeppelin's verifyCallResultFromTarget, rejects a successful call with empty
// returndata when the target has no code (Nested's fix for TOB-NESTED-2, PR #102).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and run().
import "../patch/src/test/29664-lack-of-contract-existence-checks-on-low-level-calls-trailof.sol";

/// @dev Honest delegatecall target that returns data, to show the verified helper
/// passes non-empty returndata through unchanged.
contract CollateralReader {
    function readCollateral() external view returns (uint256) {
        return NestedWallet(address(this)).collateral();
    }
}

// Patch verification for finding 29664 (delegatecall to a codeless HyVM reports success).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/29664-lack-of-contract-existence-checks-on-low-level-calls-trailof_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding29664PatchTest is Test {
    /// Same attack, patched wallet: the top-up delegatecall to the codeless 0xBEEF now
    /// reverts, so the empty call is never recorded as a success and nothing is seized.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        PositionToken token = e.token();
        NestedWallet wallet = e.wallet();
        assertEq(e.DESTROYED_HYVM().code.length, 0, "setup: target has no code");
        assertEq(token.balanceOf(address(wallet)), 1000 ether, "setup: wallet holds the position");

        vm.expectRevert(bytes("Address: call to non-contract"));
        e.run();

        // The run was rolled back: the wallet keeps its 1000 NEST, nothing is reported.
        assertEq(token.balanceOf(address(wallet)), 1000 ether, "position intact");
        assertEq(token.balanceOf(address(e)), 0, "liquidator got nothing");
        assertFalse(wallet.lastSuccess(), "no false success");
        assertFalse(wallet.seized(), "not liquidated");
        assertEq(wallet.collateral(), 1000 ether, "collateral unchanged");

        // The same execute() call made directly (not inside run()) also refuses the empty target.
        vm.expectRevert(bytes("Address: call to non-contract"));
        wallet.execute(address(0xBEEF), abi.encodeWithSignature("topUp(uint256)", 500 ether));
        console2.log("patched wallet NEST balance after attack", token.balanceOf(address(wallet)));
    }

    /// The patched execute() still runs real HyVM payloads: the top-up lands, the
    /// position becomes healthy and cannot be liquidated.
    function test_patched_topUpThroughLiveHyVMStillWorks() public {
        PositionToken token = new PositionToken();
        NestedWallet w = new NestedWallet(token);
        token.mint(address(w), 1000 ether);
        HyVM hy = new HyVM();

        w.execute(address(hy), abi.encodeWithSignature("topUp(uint256)", 500 ether));
        assertTrue(w.lastSuccess(), "success recorded");
        assertEq(w.collateral(), 1500 ether, "topped up");

        vm.expectRevert(bytes("healthy"));
        w.liquidate();
        assertEq(token.balanceOf(address(w)), 1000 ether, "still held");

        // executeChecked (the report's explicit check) is unchanged and still works too.
        w.executeChecked(address(hy), abi.encodeWithSignature("topUp(uint256)", 1 ether));
        assertEq(w.collateral(), 1501 ether, "checked top-up");
        vm.expectRevert(bytes("no code"));
        w.executeChecked(address(0xBEEF), abi.encodeWithSignature("topUp(uint256)", 1));
    }

    /// Non-empty returndata from a contract target passes, and a reverting target still
    /// bubbles its own reason, as before.
    function test_patched_returnDataAndRevertsPassThrough() public {
        PositionToken token = new PositionToken();
        NestedWallet w = new NestedWallet(token);
        CollateralReader reader = new CollateralReader();

        w.execute(address(reader), abi.encodeWithSignature("readCollateral()"));
        assertTrue(w.lastSuccess(), "returning call succeeds");

        // A contract target without the selector reverts with empty data; the helper
        // still bubbles it as "delegatecall failed", unchanged by the fix.
        vm.expectRevert(bytes("delegatecall failed"));
        w.execute(address(reader), abi.encodeWithSignature("nope()"));
    }
}
