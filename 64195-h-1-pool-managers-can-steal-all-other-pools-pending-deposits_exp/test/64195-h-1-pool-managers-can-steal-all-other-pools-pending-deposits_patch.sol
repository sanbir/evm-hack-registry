// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): there is no shared escrow
// for AsyncRequestManager to pull pending deposits from any more. A deposit goes to the
// pool's own escrow and is reserved for that pool; approvedDeposits only releases that
// reservation (Centrifuge's fix: "Remove GlobalEscrow", protocol PR #36). Everything else,
// including Spoke.requestCallback and the Exploit, is byte-for-byte the vulnerable file.
import "../patch/src/test/64195-h-1-pool-managers-can-steal-all-other-pools-pending-deposits.sol";

// Patch verification for finding 64195 (H-1: pool managers steal other pools' pending
// deposits by swapping the request manager). The control (the attack succeeds on the
// original code) is the PoC's own test,
// test/64195-h-1-pool-managers-can-steal-all-other-pools-pending-deposits_exp.sol.
//
// Run: forge test --offline -vv
contract CentrifugeManagerSwapPatchTest is Test {
    uint256 constant POOL_A = 1;
    uint256 constant ATTACKER_POOL = 999;
    uint256 constant DEPOSIT = 1000e6;

    /// Same attack, patched request manager: the fraudulent approvedDeposits callback for
    /// the attacker's pool finds nothing reserved for that pool and reverts, so no
    /// pending deposit leaves the escrow.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken tok = e.tok();
        address globalEscrow = address(e.globalEscrow());
        assertEq(tok.balanceOf(globalEscrow), DEPOSIT, "setup: pending deposits in escrow");

        vm.expectRevert(bytes("InsufficientReserve"));
        e.run();

        assertEq(tok.balanceOf(globalEscrow), DEPOSIT, "pending deposits untouched");
        assertEq(tok.balanceOf(e.attackerEscrow()), 0, "attacker pool escrow got nothing");
        assertEq(e.asyncMgr().reserved(ATTACKER_POOL), 0, "nothing reserved for attacker pool");
    }

    /// The same manager-swap attack, now with an honest investor's deposit made through
    /// the patched flow into pool A: the attacker cannot reach pool A's deposit, and pool
    /// A's own approval still works and releases exactly that deposit.
    function test_patched_honestDepositSafeAndApprovable() public {
        MockToken tok = new MockToken();
        GlobalEscrow globalEscrow = new GlobalEscrow(tok);
        AsyncRequestManager asyncMgr = new AsyncRequestManager(globalEscrow);
        Spoke spoke = new Spoke();
        HubAuth hub = new HubAuth(spoke);
        MaliciousRequestManager malicious = new MaliciousRequestManager(spoke, ATTACKER_POOL);
        spoke.setHubAuth(address(hub));
        globalEscrow.setAuth(address(asyncMgr));

        address poolAEscrow = makeAddr("poolAEscrow");
        address attackerEscrow = makeAddr("attackerEscrow");
        asyncMgr.setPoolEscrow(POOL_A, poolAEscrow);
        asyncMgr.setPoolEscrow(ATTACKER_POOL, attackerEscrow);

        // Honest investor deposits 1000 USDC into pool A.
        address investor = makeAddr("investor");
        tok.mint(investor, DEPOSIT);
        vm.startPrank(investor);
        tok.approve(address(asyncMgr), DEPOSIT);
        asyncMgr.requestDeposit(POOL_A, DEPOSIT);
        vm.stopPrank();
        assertEq(tok.balanceOf(poolAEscrow), DEPOSIT, "deposit sits in pool A's escrow");
        assertEq(asyncMgr.reserved(POOL_A), DEPOSIT, "reserved for pool A");

        // Attacker: malicious manager, fraudulent request, swap, fire approvedDeposits.
        hub.setRequestManager(ATTACKER_POOL, address(malicious));
        malicious.createFraudulentDeposit(DEPOSIT);
        hub.setRequestManager(ATTACKER_POOL, address(asyncMgr));
        vm.expectRevert(bytes("InsufficientReserve"));
        hub.fireApprovedDeposits(ATTACKER_POOL, DEPOSIT);
        assertEq(tok.balanceOf(poolAEscrow), DEPOSIT, "pool A deposit untouched");
        assertEq(tok.balanceOf(attackerEscrow), 0, "attacker got nothing");
        assertEq(asyncMgr.reserved(POOL_A), DEPOSIT, "pool A reservation intact");

        // Pool A's real approval goes through the same callback path and releases it.
        hub.setRequestManager(POOL_A, address(asyncMgr));
        hub.fireApprovedDeposits(POOL_A, DEPOSIT);
        assertEq(asyncMgr.reserved(POOL_A), 0, "pool A reservation released");
        assertEq(tok.balanceOf(poolAEscrow), DEPOSIT, "approved assets available in pool A's escrow");

        // Approving more than was deposited for pool A also fails.
        vm.expectRevert(bytes("InsufficientReserve"));
        hub.fireApprovedDeposits(POOL_A, 1);
    }
}
