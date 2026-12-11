// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RemoraToken no longer
// stores its own `stablecoin`, and PaymentSettler.settleTransferFee settles the fee
// in the settler's own (current) stablecoin, the fix Remora shipped in commit ced21ba.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-.sol";

// Patch verification for finding 61177 (PaymentSettler can change its stablecoin but
// RemoraToken can't). The control (the DoS happens on the original code) is the PoC's
// own test, test/61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-_exp.sol.
//
// Run offline: forge test --offline -vv
contract StablecoinSyncPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant RECIPIENT = address(0xBEEF);

    /// Same attack, patched contracts: after the admin switches PaymentSettler to the
    /// new stablecoin, the fee-bearing transfer still goes through.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        // Contracts the Exploit creates in run(), in order (its nonce starts at 1).
        MiniToken newStable = MiniToken(vm.computeCreateAddress(address(e), 2));
        PaymentSettler settler = PaymentSettler(vm.computeCreateAddress(address(e), 3));
        RemoraToken token = RemoraToken(vm.computeCreateAddress(address(e), 4));

        e.run();

        // No DoS: the transfer did not revert and no blocked amount was marked.
        assertFalse(e.dosOccurred(), "transfer must not be DoSed");
        assertEq(e.blockedAmount(), 0, "nothing blocked");
        assertEq(e.marker().balanceOf(SINK), 0, "no DOS-MARKER minted to the sink");

        // The transfer really happened and its fee was paid in the NEW stablecoin.
        assertEq(settler.stablecoin(), address(newStable), "settler switched stablecoin");
        assertEq(token.balanceOf(RECIPIENT), 100e18, "recipient received the tokens");
        assertEq(token.balanceOf(address(e)), 0, "sender debited");
        assertEq(newStable.balanceOf(address(settler)), 10e18, "10% fee settled in the new stablecoin");
    }

    /// Honest flow: fees follow the settler's stablecoin before and after a change.
    function test_patched_transferFeeFollowsStablecoinChange() public {
        MiniToken oldStable = new MiniToken("OLD-USD", "OLD", 6);
        MiniToken newStable = new MiniToken("USDC", "USDC", 6);
        PaymentSettler settler = new PaymentSettler(address(oldStable));
        RemoraToken token = new RemoraToken(address(oldStable), address(settler));

        token.mint(address(this), 300e18);
        oldStable.mint(address(this), 1_000e18);
        newStable.mint(address(this), 1_000e18);
        oldStable.approve(address(settler), type(uint256).max);
        newStable.approve(address(settler), type(uint256).max);

        // Before the change: fee paid in the old stablecoin.
        token.transferWithFee(RECIPIENT, 100e18);
        assertEq(oldStable.balanceOf(address(settler)), 10e18, "fee in old stablecoin");
        assertEq(token.balanceOf(RECIPIENT), 100e18, "first transfer");

        // Admin switches the stablecoin; the token needs no update.
        settler.changeStablecoin(address(newStable));

        // After the change: fee paid in the new stablecoin, old one untouched.
        token.transferWithFee(RECIPIENT, 200e18);
        assertEq(newStable.balanceOf(address(settler)), 20e18, "fee in new stablecoin");
        assertEq(oldStable.balanceOf(address(settler)), 10e18, "old stablecoin not charged again");
        assertEq(token.balanceOf(RECIPIENT), 300e18, "second transfer");
        assertEq(token.balanceOf(address(this)), 0, "sender debited");
    }

    /// The settler still refuses a zero stablecoin, and a payer without allowance in the
    /// current stablecoin cannot transfer.
    function test_patched_feeStillEnforced() public {
        MiniToken oldStable = new MiniToken("OLD-USD", "OLD", 6);
        MiniToken newStable = new MiniToken("USDC", "USDC", 6);
        PaymentSettler settler = new PaymentSettler(address(oldStable));
        RemoraToken token = new RemoraToken(address(oldStable), address(settler));

        vm.expectRevert(PaymentSettler.InvalidAddress.selector);
        settler.changeStablecoin(address(0));

        token.mint(address(this), 100e18);
        oldStable.mint(address(this), 1_000e18);
        oldStable.approve(address(settler), type(uint256).max);
        settler.changeStablecoin(address(newStable));

        // Approved only the old stablecoin: the fee in the new one cannot be pulled.
        vm.expectRevert(bytes("ALLOWANCE"));
        token.transferWithFee(RECIPIENT, 100e18);
        assertEq(token.balanceOf(address(this)), 100e18, "no transfer without the fee");
    }
}
