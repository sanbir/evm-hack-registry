// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): withdraw passes owner_
// into _beforeWithdraw, which debits requests[owner_] instead of requests[msg.sender],
// the fix Blueberry shipped in commit 09f1d2e. Exploit and the attack it runs are
// otherwise the same as the vulnerable file.
import "../patch/src/test/61458-h-05-user-can-drain-escrow-via-approved-withdrawals-pashov-a.sol";

// Patch verification for finding 61458 (approved withdraw debits msg.sender).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61458-h-05-user-can-drain-escrow-via-approved-withdrawals-pashov-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61458PatchTest is Test {
    /// Same attack, patched Vault: the approved withdraw consumes Address2's request,
    /// so Address1's later requestRedeem reverts and the escrow is not left with a
    /// dead claim.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vault vault = e.vault();
        Cash usdc = e.usdc();

        vm.expectRevert(bytes("shares"));
        e.run();

        // run() rolled back; constructor state is intact and no escrow was locked.
        assertEq(usdc.balanceOf(address(vault)), 2000 ether, "vault cash");
        assertEq(vault.redeemEscrow(), 2000 ether, "redeem escrow");
        assertEq(vault.depositEscrow(), 0, "deposit escrow");
        assertEq(vault.balanceOf(address(e.a1())), 400 ether, "a1 shares");
        assertEq(vault.balanceOf(address(e.a2())), 400 ether, "a2 shares");
        assertEq(vault.balanceOf(address(e.innocent())), 1200 ether, "innocent shares");
        assertEq(usdc.balanceOf(address(e.a1())), 0, "a1 cash");
        (uint256 a2ReqShares, uint256 a2ReqAssets) = vault.requests(address(e.a2()));
        assertEq(a2ReqShares, 0, "a2 request shares");
        assertEq(a2ReqAssets, 0, "a2 request assets");
        assertEq(vault.totalRedeemRequests(), 0, "open requests");
    }

    /// Honest flows still work: an owner can request and withdraw, and an approved
    /// spender burns the owner's shares while clearing the owner's request.
    function test_patched_ownerAndApprovedWithdrawStillWork() public {
        Cash usdc = new Cash();
        User a1 = new User();
        User a2 = new User();
        User innocent = new User();
        Vault vault = new Vault(usdc, address(a1), address(a2), address(innocent));
        usdc.mint(address(vault), 2000 ether);

        a1.request(vault, 400 ether);
        a1.withdraw(vault, 400 ether, address(a1), address(a1));
        assertEq(usdc.balanceOf(address(a1)), 400 ether, "owner withdraw");
        assertEq(vault.balanceOf(address(a1)), 0, "a1 shares burned");
        (uint256 a1ReqShares, uint256 a1ReqAssets) = vault.requests(address(a1));
        assertEq(a1ReqShares, 0, "a1 request cleared");
        assertEq(a1ReqAssets, 0, "a1 assets cleared");

        a2.approve(vault, address(a1));
        a2.request(vault, 400 ether);
        a1.withdraw(vault, 400 ether, address(a1), address(a2));
        assertEq(usdc.balanceOf(address(a1)), 800 ether, "approved withdraw paid receiver");
        assertEq(vault.balanceOf(address(a2)), 0, "a2 shares burned");
        (uint256 a2ReqShares, uint256 a2ReqAssets) = vault.requests(address(a2));
        assertEq(a2ReqShares, 0, "owner request cleared");
        assertEq(a2ReqAssets, 0, "owner assets cleared");
        assertEq(vault.depositEscrow(), 0, "deposit escrow empty");

        innocent.request(vault, 1200 ether);
        innocent.withdraw(vault, 1200 ether, address(innocent), address(innocent));
        assertEq(usdc.balanceOf(address(innocent)), 1200 ether, "remaining holder exits");
        assertEq(vault.redeemEscrow(), 0, "redeem escrow empty");
        assertEq(usdc.balanceOf(address(vault)), 0, "vault emptied");
        assertEq(vault.totalSupply(), 0, "supply burned");
    }
}
