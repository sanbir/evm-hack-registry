// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched StakedToken: _withdraw also checks ActionRestriction on owner
// (infiniFi commit 913960a9, Spearbit finding 5.1.5). The original
// test/55053-…_exp.sol is the control on the unpatched file.
import "../patch/src/test/55053-stakedtoken-holders-can-circumvent-restriction-by-approving.sol";

contract StakedTokenRestrictionPatchTest is Test {
    /// Same attack as Exploit.run. The approved withdraw reverts, Alice's shares
    /// stay put, and she receives no iUSD.
    function test_patched_exploitBlocked() public {
        MockAsset iusd = new MockAsset();
        StakedToken siusd = new StakedToken(iusd);
        Actor alice = new Actor();
        Actor anyAddress = new Actor();

        iusd.mint(address(alice), 1000e18);
        alice.deposit(siusd, iusd, 1000e18);
        siusd.setRestriction(address(alice), type(uint256).max);
        alice.approveShares(siusd, address(anyAddress), 1000e18);

        // Her own withdraw is still blocked (caller check). tryWithdraw swallows it.
        assertFalse(alice.tryWithdraw(siusd, 1000e18, address(alice), address(alice)), "direct withdraw still blocked");
        assertEq(siusd.balanceOf(address(alice)), 1000e18, "shares after direct withdraw");

        vm.expectRevert(abi.encodeWithSelector(ActionRestricted.selector, address(alice), type(uint256).max));
        anyAddress.withdraw(siusd, 1000e18, address(alice), address(alice));

        assertEq(siusd.balanceOf(address(alice)), 1000e18, "shares still locked");
        assertEq(iusd.balanceOf(address(alice)), 0, "alice received no iUSD");
        assertEq(siusd.totalAssets(), 1000e18, "vault still holds 1000 iUSD");
        assertEq(iusd.balanceOf(address(siusd)), 1000e18, "asset balance matches");
        assertEq(siusd.allowance(address(alice), address(anyAddress)), 1000e18, "allowance not spent");
        console2.log("locked shares", siusd.balanceOf(address(alice)));
        console2.log("alice iUSD", iusd.balanceOf(address(alice)));
        console2.log("vault assets", siusd.totalAssets());

        // The recorded attack entrypoint reverts with the same error, so the
        // whole run rolls back and records no payout.
        Exploit e = new Exploit();
        vm.expectRevert(abi.encodeWithSelector(ActionRestricted.selector, address(e.alice()), type(uint256).max));
        e.run();
        assertEq(e.iusd().balanceOf(address(e.alice())), 0, "run paid out nothing");
        assertEq(e.aliceAssetsAfter(), 0, "harm counter stayed 0");
        assertEq(e.siusd().totalAssets(), 0, "run left the vault empty");
        assertEq(e.siusd().balanceOf(address(e.alice())), 0, "run left no residual shares");
    }

    /// An unrestricted holder can still exit, including through an approved spender.
    /// A restriction whose timestamp has already passed does not block that exit.
    function test_patched_allowanceWithdrawStillWorks() public {
        MockAsset iusd = new MockAsset();
        StakedToken siusd = new StakedToken(iusd);
        Actor bob = new Actor();
        Actor spender = new Actor();

        iusd.mint(address(bob), 1000e18);
        bob.deposit(siusd, iusd, 1000e18);
        assertEq(siusd.balanceOf(address(bob)), 1000e18, "deposited 1000 shares");

        bob.approveShares(siusd, address(spender), 400e18);
        spender.withdraw(siusd, 400e18, address(bob), address(bob));
        assertEq(siusd.balanceOf(address(bob)), 600e18, "600 shares remain");
        assertEq(iusd.balanceOf(address(bob)), 400e18, "spender paid 400 iUSD");
        assertEq(siusd.allowance(address(bob), address(spender)), 0, "allowance spent");
        assertEq(siusd.totalAssets(), 600e18, "vault holds 600");

        bob.withdraw(siusd, 600e18, address(bob), address(bob));
        assertEq(siusd.balanceOf(address(bob)), 0, "shares cleared");
        assertEq(iusd.balanceOf(address(bob)), 1000e18, "bob holds 1000 iUSD");
        assertEq(siusd.totalAssets(), 0, "vault empty");
        assertEq(iusd.balanceOf(address(siusd)), 0, "no iUSD left in the vault");

        Actor carol = new Actor();
        iusd.mint(address(carol), 100e18);
        carol.deposit(siusd, iusd, 100e18);
        siusd.setRestriction(address(carol), block.timestamp);
        carol.withdraw(siusd, 100e18, address(carol), address(carol));
        assertEq(siusd.balanceOf(address(carol)), 0, "elapsed restriction did not lock shares");
        assertEq(iusd.balanceOf(address(carol)), 100e18, "carol received 100 iUSD");
        console2.log("bob iUSD", iusd.balanceOf(address(bob)));
        console2.log("carol iUSD", iusd.balanceOf(address(carol)));
    }
}
