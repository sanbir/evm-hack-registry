// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): L2Pool locks a fast-withdraw
// escrow in `reserved` until L1 confirms the payment or sends the compensation, and
// withdrawLiquidity redeems only the unlocked balance (Quantstamp's two-phase locking
// recommendation). Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/60698-unsafe-replyneeded-messaging-mechanism-quantstamp-boba-1-bri.sol";

// Patch verification for finding 60698 (unsafe replyNeeded messaging, Boba LP).
// The control (Alice loses 80 on the original code) is the PoC's own test,
// test/60698-unsafe-replyneeded-messaging-mechanism-quantstamp-boba-1-bri_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding60698PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched pool: the LP redeems only its 100, the compensation pays Alice
    /// her 80, so the exploit's own check that Alice ends with 0 reverts with "alice".
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("alice"));
        e.run();

        // The whole run was rolled back: nothing marked as lost.
        assertEq(address(e.marker()), address(0), "run rolled back");

        // Replay the same steps without the exploit's final checks and assert the harm.
        BridgeToken token = new BridgeToken();
        Messenger messenger = new Messenger();
        L2Pool l2 = new L2Pool(token, messenger);
        L1Pool l1 = new L1Pool(token, messenger);
        Alice alice = new Alice();
        l2.setL1(address(l1));
        l1.setL2(address(l2));

        token.mint(address(this), 100 ether);
        token.approve(address(l2), 100 ether);
        l2.addLiquidity(100 ether);
        token.mint(address(alice), 80 ether);
        alice.bridge(token, l2, 80 ether);
        assertEq(l2.reserved(), 80 ether, "escrow locked");

        messenger.relay(0); // L1 holds 0: queues clientPayL2Settlement(Alice, 80)
        assertEq(messenger.length(), 2, "compensation queued");

        l2.withdrawLiquidity(100 ether);
        assertEq(token.balanceOf(address(this)), 100 ether, "LP gets only its own 100");
        assertEq(token.balanceOf(address(l2)), 80 ether, "escrow stays in the pool");

        messenger.relay(1);
        assertEq(token.balanceOf(address(alice)), 80 ether, "Alice refunded 80");
        assertEq(token.balanceOf(address(l2)), 0, "pool empty");
        assertEq(l2.reserved(), 0, "lock released");
        console2.log("LP received", token.balanceOf(address(this)));
        console2.log("Alice refunded", token.balanceOf(address(alice)));
    }

    /// Honest fast withdraw: L1 has liquidity, pays Alice, and confirms back to L2. While
    /// the confirmation is pending the LP cannot redeem the escrow; once it lands the 80
    /// is ordinary pool liquidity and the LP redeems the full 180.
    function test_patched_fastWithdrawConfirmsAndUnlocks() public {
        BridgeToken token = new BridgeToken();
        Messenger messenger = new Messenger();
        L2Pool l2 = new L2Pool(token, messenger);
        L1Pool l1 = new L1Pool(token, messenger);
        Alice alice = new Alice();
        l2.setL1(address(l1));
        l1.setL2(address(l2));

        token.mint(address(l1), 500 ether); // L1 side has liquidity
        token.mint(address(this), 100 ether);
        token.approve(address(l2), 100 ether);
        l2.addLiquidity(100 ether);
        token.mint(address(alice), 80 ether);
        alice.bridge(token, l2, 80 ether);
        assertEq(l2.reserved(), 80 ether, "locked while in flight");

        messenger.relay(0); // L1 pays Alice and queues the confirmation
        assertEq(token.balanceOf(address(alice)), 80 ether, "Alice paid on L1");
        assertEq(token.balanceOf(address(l1)), 420 ether, "L1 paid 80");

        // Before the confirmation, half the shares redeem half of the unlocked 100.
        l2.withdrawLiquidity(50 ether);
        assertEq(token.balanceOf(address(this)), 50 ether, "only unlocked balance");

        messenger.relay(1); // clientPayL1Confirmed(80)
        assertEq(l2.reserved(), 0, "lock released");

        l2.withdrawLiquidity(50 ether);
        assertEq(token.balanceOf(address(this)), 180 ether, "LP gets 100 + the confirmed 80");
        assertEq(token.balanceOf(address(l2)), 0, "pool empty");
    }

    /// Plain liquidity without any fast withdraw is unchanged.
    function test_patched_liquidityRoundTrip() public {
        BridgeToken token = new BridgeToken();
        Messenger messenger = new Messenger();
        L2Pool l2 = new L2Pool(token, messenger);
        token.mint(address(this), 100 ether);
        token.approve(address(l2), 100 ether);
        l2.addLiquidity(100 ether);
        l2.withdrawLiquidity(40 ether);
        assertEq(token.balanceOf(address(this)), 40 ether, "pro-rata");
        assertEq(l2.totalShares(), 60 ether, "shares burned");
        assertEq(l2.reserved(), 0, "nothing locked");
    }
}
