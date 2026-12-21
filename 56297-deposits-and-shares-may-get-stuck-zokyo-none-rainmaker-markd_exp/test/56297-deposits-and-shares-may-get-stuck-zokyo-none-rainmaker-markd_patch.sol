// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TimeLockPool.transfer
// rewrites depositsOf so the recipient holds the Deposit that matches the moved
// shares. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs. TimeLockPoolFixed is left unchanged.
import "../patch/src/test/56297-deposits-and-shares-may-get-stuck-zokyo-none-rainmaker-markd.sol";

// Patch verification for finding 56297 (share transfer leaves depositsOf behind).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/56297-deposits-and-shares-may-get-stuck-zokyo-none-rainmaker-markd_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56297PatchTest is Test {
    uint256 constant AMOUNT = 1_000 ether;

    /// Same attack, patched pool: transfer moves the Deposit with the shares, so
    /// the sink can withdraw. Exploit.run() then reverts on require(!user2Withdrew).
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("user2"));
        e.run();

        // run() creates the pool inside the call, so replay the same steps to
        // observe that the 1000 tokens are no longer stuck.
        DepositToken token = new DepositToken();
        TimeLockPool pool = new TimeLockPool(token);
        Depositor user1 = new Depositor();
        ShareSink user2 = new ShareSink();

        token.mint(address(user1), AMOUNT);
        user1.approveAndDeposit(pool, token, AMOUNT);
        user1.xfer(pool, address(user2), AMOUNT);

        assertFalse(user1.tryWithdraw(pool), "sender no longer holds the deposit");
        assertTrue(user2.tryWithdraw(pool), "recipient withdraws");
        assertEq(token.balanceOf(address(user2)), AMOUNT, "tokens out");
        assertEq(token.balanceOf(address(pool)), 0, "pool empty");
        assertEq(pool.shareBalance(address(user2)), 0, "shares burned");
    }

    /// Honest deposit and withdraw still return the tokens, with no transfer.
    function test_patched_depositAndWithdrawStillWork() public {
        DepositToken token = new DepositToken();
        TimeLockPool pool = new TimeLockPool(token);
        Depositor user1 = new Depositor();

        token.mint(address(user1), AMOUNT);
        user1.approveAndDeposit(pool, token, AMOUNT);

        assertEq(token.balanceOf(address(pool)), AMOUNT, "pool holds the deposit");
        assertEq(pool.shareBalance(address(user1)), AMOUNT, "shares minted");
        assertTrue(user1.tryWithdraw(pool), "depositor withdraws");
        assertEq(token.balanceOf(address(user1)), AMOUNT, "tokens returned");
        assertEq(token.balanceOf(address(pool)), 0, "pool empty");
        assertEq(pool.shareBalance(address(user1)), 0, "shares burned");
    }

    /// After a full share transfer the recipient holds the Deposit and can withdraw.
    function test_patched_transferMovesDepositToRecipient() public {
        DepositToken token = new DepositToken();
        TimeLockPool pool = new TimeLockPool(token);
        Depositor user1 = new Depositor();
        ShareSink user2 = new ShareSink();

        token.mint(address(user1), AMOUNT);
        user1.approveAndDeposit(pool, token, AMOUNT);
        user1.xfer(pool, address(user2), AMOUNT);

        assertEq(pool.shareBalance(address(user1)), 0, "sender shares moved");
        assertEq(pool.shareBalance(address(user2)), AMOUNT, "recipient holds shares");
        assertEq(pool.depositsLeftOnSender(), 0, "deposit left the sender");
        assertTrue(user2.tryWithdraw(pool), "recipient withdraws");
        assertEq(token.balanceOf(address(user2)), AMOUNT, "tokens out");
        assertEq(token.balanceOf(address(pool)), 0, "pool empty");
    }

    /// A later 1000-share deposit can move even when an earlier 500-share lock is smaller.
    function test_patched_transferLaterDepositWhenEarlierIsSmaller() public {
        DepositToken token = new DepositToken();
        TimeLockPool pool = new TimeLockPool(token);
        Depositor user1 = new Depositor();
        ShareSink user2 = new ShareSink();

        token.mint(address(user1), 500 ether);
        user1.approveAndDeposit(pool, token, 500 ether);
        token.mint(address(user1), AMOUNT);
        user1.approveAndDeposit(pool, token, AMOUNT);

        user1.xfer(pool, address(user2), AMOUNT);

        assertEq(pool.shareBalance(address(user1)), 500 ether, "sender keeps the first lock");
        assertEq(pool.shareBalance(address(user2)), AMOUNT, "recipient holds 1000 shares");
        (, uint256 senderShares,,) = pool.depositsOf(address(user1), 0);
        (, uint256 recipientShares,,) = pool.depositsOf(address(user2), 0);
        assertEq(senderShares, 500 ether, "sender keeps the 500 deposit");
        assertEq(recipientShares, AMOUNT, "recipient received the 1000 deposit");
        assertTrue(user2.tryWithdraw(pool), "recipient withdraws");
        assertEq(token.balanceOf(address(user2)), AMOUNT, "tokens out");
        assertEq(token.balanceOf(address(pool)), 500 ether, "first lock stays in the pool");
    }

    /// Self-transfer of one lock leaves both Deposit entries and the share total unchanged.
    function test_patched_selfTransferKeepsDeposits() public {
        DepositToken token = new DepositToken();
        TimeLockPool pool = new TimeLockPool(token);
        Depositor user1 = new Depositor();

        token.mint(address(user1), 500 ether);
        user1.approveAndDeposit(pool, token, 500 ether);
        token.mint(address(user1), AMOUNT);
        user1.approveAndDeposit(pool, token, AMOUNT);

        vm.prank(address(user1));
        pool.transfer(address(user1), 500 ether);

        assertEq(pool.shareBalance(address(user1)), 1500 ether, "self-transfer is a share no-op");
        (, uint256 firstShares,,) = pool.depositsOf(address(user1), 0);
        (, uint256 secondShares,,) = pool.depositsOf(address(user1), 1);
        assertEq(firstShares, 500 ether, "first deposit stays");
        assertEq(secondShares, AMOUNT, "second deposit stays");
    }
}
