// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OmoRouter.redeem
// drops the caller-supplied owner and pulls shares from msg.sender, the change
// Pashov H-01 recommends. Everything else is byte-for-byte the vulnerable file,
// including OmoRouterFixed. The Exploit still sends the original four-argument
// redeem calldata through IOmoRouterV1, because the patched router no longer
// declares that function.
import "../patch/src/test/53319-h-01-anyone-can-redeem-from-users-and-take-the-funds-pashov.sol";

// Patch verification for finding 53319 (anyone can redeem another user's shares).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53319-h-01-anyone-can-redeem-from-users-and-take-the-funds-pashov_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53319PatchTest is Test {
    uint256 constant AMOUNT = 1000 ether;

    /// Same attack, patched router: the four-argument redeem hits no function
    /// and reverts, so the victim keeps 1000 shares and the vault keeps 1000 assets.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockAsset asset = e.asset();
        OmoVault vault = e.vault();
        Victim victim = e.victim();
        OmoRouter router = e.router();

        vm.expectRevert(bytes(""));
        e.run();

        // run() rolled back, including the mint and deposit. Rebuild the same
        // victim position and send the original four-argument attack call.
        asset.mint(address(victim), AMOUNT);
        victim.fundAndApprove(asset, vault, address(router), AMOUNT);
        assertEq(vault.balanceOf(address(victim)), AMOUNT, "setup: victim shares");
        assertEq(asset.balanceOf(address(vault)), AMOUNT, "setup: vault assets");
        assertEq(asset.balanceOf(address(this)), 0, "setup: attacker assets");

        (bool ok,) = address(router).call(
            abi.encodeWithSelector(
                bytes4(keccak256("redeem(uint256,uint256,address,address)")),
                uint256(1),
                AMOUNT,
                address(this),
                address(victim)
            )
        );
        assertFalse(ok, "four-argument redeem must miss");
        assertEq(vault.balanceOf(address(victim)), AMOUNT, "victim shares remain");
        assertEq(asset.balanceOf(address(this)), 0, "attacker got nothing");
        assertEq(asset.balanceOf(address(vault)), AMOUNT, "vault still holds assets");
        assertEq(asset.balanceOf(address(victim)), 0, "victim assets unchanged");
    }

    /// The share owner can still redeem through the patched router: deposit,
    /// approve, and redeem pays the 1000 assets back to the owner.
    function test_patched_ownerRedeemsOwnShares() public {
        Exploit e = new Exploit();
        MockAsset asset = e.asset();
        OmoVault vault = e.vault();
        Victim victim = e.victim();
        OmoRouter router = e.router();

        asset.mint(address(victim), AMOUNT);
        victim.fundAndApprove(asset, vault, address(router), AMOUNT);
        assertEq(vault.balanceOf(address(victim)), AMOUNT, "owner deposit");

        vm.prank(address(this));
        (bool stolen,) = address(router).call(
            abi.encodeWithSelector(
                bytes4(keccak256("redeem(uint256,uint256,address)")),
                uint256(1),
                AMOUNT,
                address(this)
            )
        );
        assertFalse(stolen, "stranger redeemed the owner's shares");
        assertEq(vault.balanceOf(address(victim)), AMOUNT, "shares stayed with owner");
        assertEq(asset.balanceOf(address(this)), 0, "stranger received assets");

        vm.prank(address(victim));
        uint256 out = router.redeem(1, AMOUNT, address(victim));
        assertEq(out, AMOUNT, "owner redeem amount");
        assertEq(asset.balanceOf(address(victim)), AMOUNT, "owner received assets");
        assertEq(vault.balanceOf(address(victim)), 0, "owner shares burned");
        assertEq(asset.balanceOf(address(vault)), 0, "vault paid out");
    }
}
