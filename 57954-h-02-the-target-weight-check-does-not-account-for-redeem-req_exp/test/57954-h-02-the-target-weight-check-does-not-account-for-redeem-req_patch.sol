// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BasketManager.proposeRebalance
// compares the weight with a target raised by the share of the book owed to pending
// redeems, the change Cove shipped in _isTargetWeightMet (cove-contracts-core PR #197).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/57954-h-02-the-target-weight-check-does-not-account-for-redeem-req.sol";

// Patch verification for finding 57954 (Pashov H-02, Cove target-weight check ignores
// pending redeems). The control (the rebalance is rejected and the redeem stays locked on
// the original code) is the PoC's own test,
// test/57954-h-02-the-target-weight-check-does-not-account-for-redeem-req_exp.sol.
//
// Run offline: forge test --offline -vv
contract TargetWeightPatchTest is Test {
    /// Same run, patched basket: the weight check passes, the redeemer is paid, so the
    /// exploit's assertion that the rebalance was rejected fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        BasketManager basket = e.basket();

        vm.expectRevert(bytes("rebalance was allowed"));
        e.run();

        // The same state the exploit builds, outside the reverting run: the 600 redeem is paid.
        basket.queueRedeem(address(this), 600 ether);
        assertTrue(basket.proposeRebalance(), "rebalance accepted");
        assertEq(basket.afterTradeWeight(), 1600, "quoted weight 16 percent, redeem still inside");
        assertEq(basket.deviation(), 60, "60 bps from the redeem-adjusted 1540 target");
        assertTrue(basket.met(), "target met");
        assertEq(token.balanceOf(address(this)), 600 ether, "redeemer paid 600");
        assertEq(token.balanceOf(address(basket)), 1000 ether, "basket keeps its free 1000");
        assertEq(basket.pendingRedeem(), 0, "redeem settled");
        assertEq(basket.baseBalance(), 1000 ether, "base balance back to 1000");
        console2.log("patched deviation bps", basket.deviation());
        console2.log("redeemer paid", token.balanceOf(address(this)));
    }

    /// With no pending redeem the target is the configured one: an on-target book passes
    /// with deviation 0.
    function test_patched_noRedeemUsesConfiguredTarget() public {
        MockToken token = new MockToken();
        BasketManager basket = new BasketManager(address(token));
        assertTrue(basket.proposeRebalance(), "on-target book passes");
        assertEq(basket.afterTradeWeight(), 1000, "10 percent");
        assertEq(basket.deviation(), 0, "no deviation");
        assertEq(token.balanceOf(address(basket)), 1000 ether, "nothing paid out");
    }

    /// The check still rejects real drift: 1600 of base with no redeem pending is 16 percent
    /// against the configured 10 percent target, 600 bps over, and nothing moves.
    function test_patched_weightCheckStillRejectsRealDrift() public {
        MockToken token = new MockToken();
        BasketManager basket = new BasketManager(address(token));
        // baseBalance is slot 1 (token is slot 0; the two constants take no storage).
        vm.store(address(basket), bytes32(uint256(1)), bytes32(uint256(1600 ether)));
        assertEq(basket.baseBalance(), 1600 ether, "slot");

        assertFalse(basket.proposeRebalance(), "drift rejected");
        assertEq(basket.afterTradeWeight(), 1600, "16 percent");
        assertEq(basket.deviation(), 600, "600 bps from the configured target");
        assertFalse(basket.met(), "not met");
    }
}
