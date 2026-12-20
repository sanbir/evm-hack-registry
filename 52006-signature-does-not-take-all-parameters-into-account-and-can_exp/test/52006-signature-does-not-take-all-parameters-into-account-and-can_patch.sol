// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): allocateFunds requires
// the named FUND_MANAGER, matching RFX's shipped onlyRole(FUND_MANAGER_ROLE) after
// they dropped signature authorization. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/52006-signature-does-not-take-all-parameters-into-account-and-can.sol";

// Patch verification for finding 52006 (Common Pool signature omits nonce/expiry).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/52006-signature-does-not-take-all-parameters-into-account-and-can_exp.sol.
//
// Run offline: forge test --offline -vv
contract SignatureReplayPatchTest is Test {
    /// Same attack, patched pool: the Exploit is not the fund manager, so the first
    /// allocateFunds reverts and the pool keeps its 2000e8 inventory.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CommonPool pool = e.pool();
        MockToken token = e.token();

        assertEq(token.balanceOf(address(pool)), 2000e8, "setup: pool inventory");
        assertEq(token.balanceOf(address(e)), 0, "setup: market empty");
        assertTrue(pool.FUND_MANAGER() != address(e), "exploit is not the fund manager");

        vm.expectRevert(bytes("Unauthorized"));
        e.run();

        assertEq(token.balanceOf(address(pool)), 2000e8, "pool inventory intact");
        assertEq(token.balanceOf(address(e)), 0, "market received nothing");
        assertEq(pool.orderNonce(), 0, "nonce not advanced");
    }

    /// The named fund manager can still allocate; a replay observer cannot.
    function test_patched_fundManagerAllocateStillWorks() public {
        MockToken token = new MockToken();
        address market = address(0xBEEF);
        CommonPool pool = new CommonPool(token, market);
        token.mint(address(pool), 2000e8);

        CommonPool.Signature memory sig;
        address manager = pool.FUND_MANAGER();

        vm.prank(address(0xA11CE));
        vm.expectRevert(bytes("Unauthorized"));
        pool.allocateFunds(1000e8, sig);
        assertEq(token.balanceOf(address(pool)), 2000e8, "observer allocate blocked");

        vm.prank(manager);
        pool.allocateFunds(1000e8, sig);
        assertEq(token.balanceOf(market), 1000e8, "first allocate");
        assertEq(token.balanceOf(address(pool)), 1000e8, "pool after first");
        assertEq(pool.orderNonce(), 1, "nonce after first");

        vm.prank(manager);
        pool.allocateFunds(1000e8, sig);
        assertEq(token.balanceOf(market), 2000e8, "second honest allocate");
        assertEq(token.balanceOf(address(pool)), 0, "pool emptied by manager");
        assertEq(pool.orderNonce(), 2, "nonce after second");
    }
}
