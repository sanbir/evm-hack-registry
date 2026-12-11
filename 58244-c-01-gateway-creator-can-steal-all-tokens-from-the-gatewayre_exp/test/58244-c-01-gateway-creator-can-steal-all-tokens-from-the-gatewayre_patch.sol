// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GatewayRegistry.unregister()
// also runs `delete stakes[peerIdHash]`, the fix Subsquid shipped in the fixes-review
// commit 4bcd8ee. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the Alice actor that run the attack.
import "../patch/src/test/58244-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre.sol";

// Patch verification for finding 58244 (re-registered peerId double-unstakes from GatewayRegistry).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58244-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre_exp.sol.
//
// Run offline: forge test --offline -vv
contract GatewayRegistryPatchTest is Test {
    uint256 constant AMOUNT = 100 ether;

    /// Same attack, patched registry: after unregister the old stakes are gone, so the
    /// second unstake on the re-registered peerId has nothing to unstake and reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 token = e.token();
        GatewayRegistry registry = e.registry();
        Alice alice = e.alice();

        // 1) The PoC's own entry point reverts as a whole.
        vm.expectRevert(bytes("Not enough funds to unstake"));
        e.run();
        assertEq(token.balanceOf(address(alice)), 0, "alice got nothing");
        assertEq(e.stolen(), 0, "nothing stolen");

        // 2) The same steps one by one, to show Bob's stake survives the attack.
        //    Bob (the Exploit contract) registers and stakes 100 SQD.
        token.mint(address(e), AMOUNT);
        vm.startPrank(address(e));
        token.approve(address(registry), type(uint256).max);
        registry.register(bytes("bob"), "", address(0));
        registry.stake(bytes("bob"), AMOUNT, 0);
        vm.stopPrank();
        //    Alice registers and stakes 100 SQD.
        token.mint(address(alice), AMOUNT);
        alice.registerAndStake(AMOUNT);
        assertEq(token.balanceOf(address(registry)), 2 * AMOUNT, "registry holds 200");

        //    Alice's unstake -> unregister -> register -> unstake: the last call reverts.
        vm.expectRevert(bytes("Not enough funds to unstake"));
        alice.exploit(AMOUNT);

        // HARM CHECK: the registry still holds both stakes; Alice took nothing beyond them.
        assertEq(token.balanceOf(address(registry)), 2 * AMOUNT, "registry keeps 200");
        assertEq(token.balanceOf(address(alice)), 0, "alice holds 0 (her 100 still staked)");
        assertEq(registry.unstakeable(bytes("bob")), AMOUNT, "bob can still unstake 100");

        // Bob withdraws his full stake.
        vm.prank(address(e));
        registry.unstake(bytes("bob"), AMOUNT);
        assertEq(token.balanceOf(address(e)), AMOUNT, "bob got his 100 back");
    }

    /// An honest operator can unstake, unregister, re-register the same peerId and start
    /// over: the recycled gateway begins with an empty stake list and works normally, and
    /// another gateway's stake is untouched.
    function test_patched_unregisterAndReRegisterStillWork() public {
        MockERC20 token = new MockERC20();
        MockRouter router = new MockRouter();
        GatewayRegistry registry = new GatewayRegistry(token, router);
        address bob = address(0xB0B);
        address alice = address(0xA11CE);
        token.mint(bob, AMOUNT);
        token.mint(alice, AMOUNT);

        vm.startPrank(bob);
        token.approve(address(registry), type(uint256).max);
        registry.register(bytes("bob"), "", address(0));
        registry.stake(bytes("bob"), AMOUNT, 0);
        vm.stopPrank();

        vm.startPrank(alice);
        token.approve(address(registry), type(uint256).max);
        registry.register(bytes("alice"), "", address(0x6a7e));
        registry.stake(bytes("alice"), AMOUNT, 0);
        // Unregister is still blocked while tokens are staked.
        vm.expectRevert(bytes("Gateway has staked tokens"));
        registry.unregister(bytes("alice"));
        // Legitimate exit.
        registry.unstake(bytes("alice"), AMOUNT);
        assertEq(token.balanceOf(alice), AMOUNT, "alice unstaked her 100");
        registry.unregister(bytes("alice"));
        assertEq(registry.getStakes(bytes("alice")).length, 0, "stakes cleared on unregister");

        // Re-register the same peerId: nothing is unstakeable until she stakes again.
        registry.register(bytes("alice"), "", address(0x6a7e));
        assertEq(registry.unstakeable(bytes("alice")), 0, "fresh gateway has nothing to unstake");
        registry.stake(bytes("alice"), 40 ether, 0);
        assertEq(registry.unstakeable(bytes("alice")), 40 ether, "new stake is unstakeable");
        registry.unstake(bytes("alice"), 40 ether);
        assertEq(token.balanceOf(alice), AMOUNT, "alice back to 100");
        vm.stopPrank();

        // Bob's gateway is unaffected.
        assertEq(token.balanceOf(address(registry)), AMOUNT, "registry holds bob's 100");
        vm.prank(bob);
        registry.unstake(bytes("bob"), AMOUNT);
        assertEq(token.balanceOf(bob), AMOUNT, "bob got his 100 back");
        assertEq(token.balanceOf(address(registry)), 0, "registry empty after both exits");
    }
}
