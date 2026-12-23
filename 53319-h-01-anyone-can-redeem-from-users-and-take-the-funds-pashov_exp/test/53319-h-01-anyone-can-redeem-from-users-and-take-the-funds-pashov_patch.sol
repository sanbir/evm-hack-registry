// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OmoRouter.redeem
// keeps its four-argument interface but first requires owner == msg.sender,
// the "owner is only msg.sender" rule Pashov H-01 recommends. Everything else,
// including the Exploit and OmoRouterFixed, is the vulnerable file unchanged
// (apart from the header comment).
import "../patch/src/test/53319-h-01-anyone-can-redeem-from-users-and-take-the-funds-pashov.sol";

// Patch verification for finding 53319 (anyone can redeem another user's shares).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53319-h-01-anyone-can-redeem-from-users-and-take-the-funds-pashov_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53319PatchTest is Test {
    uint256 constant AMOUNT = 1000 ether;

    /// Same attack, patched router: redeem(1, 1000e18, attacker, victim) reverts
    /// with "not owner", so the victim keeps 1000 shares and the vault keeps 1000 assets.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockAsset asset = e.asset();
        OmoVault vault = e.vault();
        Victim victim = e.victim();
        OmoRouter router = e.router();

        vm.expectRevert(bytes("not owner"));
        e.run();

        // run() rolled back, including the mint and deposit. Rebuild the same
        // victim position and send the same attack call directly.
        asset.mint(address(victim), AMOUNT);
        victim.fundAndApprove(asset, vault, address(router), AMOUNT);
        assertEq(vault.balanceOf(address(victim)), AMOUNT, "setup: victim shares");
        assertEq(asset.balanceOf(address(vault)), AMOUNT, "setup: vault assets");
        assertEq(asset.balanceOf(address(this)), 0, "setup: attacker assets");

        vm.expectRevert(bytes("not owner"));
        router.redeem(1, AMOUNT, address(this), address(victim));

        assertEq(vault.balanceOf(address(victim)), AMOUNT, "victim shares remain");
        assertEq(vault.allowance(address(victim), address(router)), AMOUNT, "victim allowance unspent");
        assertEq(asset.balanceOf(address(this)), 0, "attacker got nothing");
        assertEq(asset.balanceOf(address(vault)), AMOUNT, "vault still holds assets");
    }

    /// The share owner can still redeem through the patched router, with the same
    /// four-argument call, to themselves or to another receiver they choose.
    function test_patched_ownerRedeemsOwnShares() public {
        Exploit e = new Exploit();
        MockAsset asset = e.asset();
        OmoVault vault = e.vault();
        Victim victim = e.victim();
        OmoRouter router = e.router();
        address payee = makeAddr("payee");

        asset.mint(address(victim), AMOUNT);
        victim.fundAndApprove(asset, vault, address(router), AMOUNT);
        assertEq(vault.balanceOf(address(victim)), AMOUNT, "owner deposit");

        vm.prank(address(victim));
        uint256 out = router.redeem(1, 400 ether, address(victim), address(victim));
        assertEq(out, 400 ether, "owner redeem amount");
        assertEq(asset.balanceOf(address(victim)), 400 ether, "owner received assets");

        vm.prank(address(victim));
        out = router.redeem(1, 600 ether, payee, address(victim));
        assertEq(out, 600 ether, "owner redeem to payee");
        assertEq(asset.balanceOf(payee), 600 ether, "payee received assets");

        assertEq(vault.balanceOf(address(victim)), 0, "owner shares burned");
        assertEq(asset.balanceOf(address(vault)), 0, "vault paid out");
    }
}
