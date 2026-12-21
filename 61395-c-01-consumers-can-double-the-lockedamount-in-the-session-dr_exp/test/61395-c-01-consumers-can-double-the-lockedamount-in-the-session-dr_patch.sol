// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CredibleAccountModule
// accepts a locked token only when claimedAmount is still 0, the check Etherspot
// shipped in commit 1fd7c99. Everything else is byte-for-byte the vulnerable file,
// including CredibleAccountModuleFixed, the Exploit and the attack it runs.
import "../patch/src/test/61395-c-01-consumers-can-double-the-lockedamount-in-the-session-dr.sol";

// Patch verification for finding 61395 (a batch consumes lockedAmount twice).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61395-c-01-consumers-can-double-the-lockedamount-in-the-session-dr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61395PatchTest is Test {
    /// Same attack, patched module: the second batch item fails the claimedAmount == 0
    /// check, so claimedAmount stays 1000 and run() reverts on its own assertion.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        SmartWallet wallet = e.wallet();
        address invoice = e.INVOICE();

        vm.expectRevert(bytes("lock was counted twice"));
        e.run();

        // The run was rolled back: the extra 1000 never left the wallet.
        assertEq(token.balanceOf(address(this)), 0, "caller took nothing");
        assertEq(token.balanceOf(invoice), 0, "invoice unpaid after revert");
        assertEq(token.balanceOf(address(wallet)), 0, "mint rolled back with the run");
        assertEq(e.claimed(), 0, "claimedAmount not stored on the exploit");
        assertEq(e.extraTaken(), 0, "no extra recorded");
        assertEq(e.claimPaid(), 0, "claim not reached");

        // Same module, same two-item batch, without the exploit's buggy require:
        // the lock is consumed once, the caller gets no extra, claim pays 1000.
        token.mint(address(wallet), 2_000 ether);
        wallet.approveToken(token, address(e.module()));
        e.module().enableSession(address(e), address(token), 1_000 ether);
        uint256 taken = e.module().executeBatch(
            address(e), address(wallet), address(token), invoice, address(this)
        );
        assertEq(taken, 1_000 ether, "only one item executes");
        assertEq(e.module().claimedAmountOf(address(e)), 1_000 ether, "lock counted once");
        assertEq(token.balanceOf(address(this)), 0, "caller received no extra");
        assertEq(token.balanceOf(invoice), 1_000 ether, "invoice received the single lock");
        assertEq(token.balanceOf(address(wallet)), 1_000 ether, "second lock stayed in the wallet");
        assertTrue(e.module().isSessionClaimed(address(e)), "session can be claimed");
        assertEq(e.module().claim(address(e)), 1_000 ether, "claim pays the lock");
    }

    /// An honest session still consumes its lock once and settles: a two-item batch
    /// of the locked amount moves 1000, the wallet keeps 1000, and claim pays 1000.
    function test_patched_sessionConsumesLockOnceAndClaims() public {
        Token token = new Token();
        CredibleAccountModule module = new CredibleAccountModule();
        SmartWallet wallet = new SmartWallet();
        address invoice = address(0x2222222222222222222222222222222222222222);
        uint256 lock = 1_000 ether;

        token.mint(address(wallet), lock * 2);
        wallet.approveToken(token, address(module));
        module.enableSession(address(this), address(token), lock);

        uint256 taken = module.executeBatch(address(this), address(wallet), address(token), invoice, address(this));
        assertEq(taken, lock, "only one item executes");
        assertEq(module.claimedAmountOf(address(this)), lock, "lock counted once");
        assertEq(token.balanceOf(address(this)), 0, "caller received no extra");
        assertEq(token.balanceOf(invoice), lock, "invoice received the single lock");
        assertEq(token.balanceOf(address(wallet)), lock, "second lock stayed in the wallet");
        assertTrue(module.isSessionClaimed(address(this)), "session can be claimed");
        assertEq(module.claim(address(this)), lock, "claim pays the lock");
        assertEq(module.lockedAmountOf(address(this)), lock, "lock unchanged");
    }
}
