// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): UnwindingModule.applyLosses
// sets slashIndex back to 1e18 when the unwinding bucket is empty, the reset Spearbit
// recommended. Everything else is the vulnerable file, including Exploit.run().
import {
    Exploit,
    ReceiptToken,
    UnwindingModule,
    LockingController,
    User,
    IUnwinding
} from "../patch/src/test/55055-lock-of-user-funds-due-to-zero-slashindex-update-spearbit-no.sol";

// Patch verification for finding 55055 (slashIndex left at 0 after a full burn).
// The control (withdraw panics and the controller keeps 1000 iUSD) is the PoC's own test,
// test/55055-lock-of-user-funds-due-to-zero-slashindex-update-spearbit-no_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55055PatchTest is Test {
    uint256 internal constant N = 1000 ether;
    uint256 internal constant BUCKET = 250 ether;

    /// Same run, patched module: the wiped bucket restores slashIndex, withdraw pays,
    /// and the exploit's require that the index stayed 0 reverts. Replaying the same
    /// steps without that require leaves the user holding N and the controller empty.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("slashIndex not zero"));
        e.run();

        assertEq(e.receipt().balanceOf(address(e.locker())), 0, "reverted run left nothing locked");
        assertEq(e.receipt().balanceOf(address(e.user())), 0, "reverted run paid nothing");
        assertEq(e.paidOut(), 0, "paidOut not committed");
        assertEq(e.heldAfter(), 0, "heldAfter not committed");
        assertEq(e.module().slashIndex(), 1e18, "index still the initial 1e18");
        assertEq(e.module().totalReceiptTokens(), 0, "no bucket recorded");

        e.seedBucket();
        e.lockUser();
        e.slashAll();
        assertEq(e.module().slashIndex(), 1e18, "wiped bucket restored the index");
        assertEq(e.module().totalReceiptTokens(), 0, "bucket empty");
        assertEq(e.receipt().balanceOf(address(e.locker())), N, "locker holds N before withdraw");

        uint256 paid = e.locker().withdraw(address(e.user()));
        assertEq(paid, N, "withdraw pays N");
        assertEq(e.receipt().balanceOf(address(e.user())), N, "user received N");
        assertEq(e.receipt().balanceOf(address(e.locker())), 0, "locker released N");
        assertEq(e.module().lastRewardWeight(), N, "division used slashIndex 1e18");

        emit log_named_uint("PATCHED slashIndex", e.module().slashIndex());
        emit log_named_uint("PATCHED user received", e.receipt().balanceOf(address(e.user())));
        emit log_named_uint("PATCHED locker balance", e.receipt().balanceOf(address(e.locker())));
    }

    /// A loss that leaves receipts in the bucket still scales slashIndex, and withdraw
    /// still pays the locked balance. A later full wipe restores 1e18, so the next
    /// partial loss scales from 1.0 again.
    function test_patched_partialLossScalesAndWithdrawPays() public {
        (ReceiptToken receipt, UnwindingModule module, LockingController locker, User user) = _fresh();

        module.applyLosses(0);
        assertEq(module.slashIndex(), 1e18, "zero loss is a no-op");
        assertEq(module.totalReceiptTokens(), BUCKET, "bucket unchanged");

        module.applyLosses(100 ether);
        assertEq(module.slashIndex(), 6e17, "1e18 * 150 / 250");
        assertEq(module.totalReceiptTokens(), 150 ether, "150 left in the bucket");

        uint256 paid = locker.withdraw(address(user));
        assertEq(paid, N, "partial loss still pays N");
        assertEq(receipt.balanceOf(address(user)), N, "user received N");
        assertEq(receipt.balanceOf(address(locker)), 0, "locker released N");
        assertEq(module.lastRewardWeight(), (N * 1e18) / 6e17, "division used 0.6e18");

        (ReceiptToken receipt2, UnwindingModule module2, LockingController locker2, User user2) = _fresh();
        module2.applyLosses(BUCKET);
        assertEq(module2.slashIndex(), 1e18, "full wipe restores 1e18");
        assertEq(module2.totalReceiptTokens(), 0, "bucket wiped");

        receipt2.mint(address(module2), BUCKET);
        module2.syncDeposits(BUCKET);
        module2.applyLosses(100 ether);
        assertEq(module2.slashIndex(), 6e17, "next partial loss scales from 1e18");

        uint256 paid2 = locker2.withdraw(address(user2));
        assertEq(paid2, N, "withdraw after a restored index pays N");
        assertEq(receipt2.balanceOf(address(user2)), N, "second user received N");
        assertEq(receipt2.balanceOf(address(locker2)), 0, "second locker released N");

        emit log_named_uint("PARTIAL slashIndex", 6e17);
        emit log_named_uint("PARTIAL user received", receipt.balanceOf(address(user)));
    }

    function _fresh()
        internal
        returns (ReceiptToken receipt, UnwindingModule module, LockingController locker, User user)
    {
        receipt = new ReceiptToken();
        module = new UnwindingModule(receipt);
        locker = new LockingController(receipt, IUnwinding(address(module)));
        user = new User(receipt);
        receipt.mint(address(module), BUCKET);
        module.syncDeposits(BUCKET);
        receipt.mint(address(user), N);
        user.deposit(locker, N);
    }
}
