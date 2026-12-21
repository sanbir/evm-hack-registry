// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched Burve.mint sends island shares to address(this). redeem burns that
// balance. The Exploit in this copy is otherwise the original attack.
import "../patch/src/test/55214-h-03-incorrect-recipient-results-in-the-inability-to-properl.sol";

// Patch verification for finding 55214 (island shares minted to the user).
// The control on the original code is the PoC's own test,
// test/55214-h-03-incorrect-recipient-results-in-the-inability-to-properl_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55214PatchTest is Test {
    uint256 internal constant N = 1000 ether;

    /// Same run, patched Burve: the user does not receive the island shares, so the
    /// exploit's check reverts and the mint is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 underlying = e.underlying();
        Island island = e.island();
        Burve burve = e.burve();

        assertEq(underlying.balanceOf(address(e)), N * 2, "setup: seed");
        assertEq(underlying.balanceOf(address(island)), 0, "setup: island empty");

        vm.expectRevert(bytes("shares went to the user"));
        e.run();

        assertEq(e.stuck(), 0, "nothing recorded as stuck");
        assertEq(e.userShares(), 0, "user share read rolled back");
        assertFalse(e.redeemReverted(), "redeem was not reached");
        assertEq(e.controlPaid(), 0, "control path not reached");
        assertEq(island.balanceOf(address(e)), 0, "user holds no island shares");
        assertEq(island.balanceOf(address(burve)), 0, "burve holds no island shares");
        assertEq(underlying.balanceOf(address(island)), 0, "island holds 0");
        assertEq(underlying.balanceOf(address(e)), N * 2, "seed returned");
        assertEq(underlying.balanceOf(address(e.controlIsland())), 0, "control island empty");

        emit log_named_uint("patched island underlying", underlying.balanceOf(address(island)));
        emit log_named_uint("patched seed kept", underlying.balanceOf(address(e)));
    }

    /// A caller who mints the island range, including with mintToSelf false, can redeem
    /// the 1000 underlying. A non-zero range still mints to the Burve and redeems.
    function test_patched_islandRedeemReturnsUnderlying() public {
        MockERC20 underlying = new MockERC20();
        Island island = new Island(underlying);
        Burve burve = new Burve(island, false);
        underlying.mint(address(this), N * 2);
        underlying.approve(address(burve), N * 2);

        burve.mint(Burve.Range({lower: 0, upper: 0}), N, address(this));
        assertEq(island.balanceOf(address(burve)), N, "burve holds the island shares");
        assertEq(island.balanceOf(address(this)), 0, "user holds no island shares");
        assertEq(underlying.balanceOf(address(island)), N, "island holds 1000");
        assertEq(underlying.balanceOf(address(this)), N, "1000 still unspent");
        assertEq(burve.burveShares(address(this)), N, "burve shares recorded");

        burve.redeem(N);
        assertEq(underlying.balanceOf(address(this)), N * 2, "island redeem pays 1000");
        assertEq(underlying.balanceOf(address(island)), 0, "island empty");
        assertEq(island.balanceOf(address(burve)), 0, "island shares burned");

        burve.mint(Burve.Range({lower: int24(60), upper: int24(120)}), N, address(this));
        assertEq(island.balanceOf(address(burve)), N, "range shares sit on the burve");
        assertEq(island.balanceOf(address(this)), 0, "range shares not sent to the user");
        burve.redeem(N);
        assertEq(underlying.balanceOf(address(this)), N * 2, "range redeem pays 1000");
        assertEq(underlying.balanceOf(address(island)), 0, "island empty after range redeem");

        Island controlIsland = new Island(underlying);
        Burve control = new Burve(controlIsland, true);
        underlying.mint(address(this), N);
        underlying.approve(address(control), N);
        control.mint(Burve.Range({lower: 0, upper: 0}), N, address(this));
        assertEq(controlIsland.balanceOf(address(control)), N, "control burve holds the shares");
        control.redeem(N);
        assertEq(underlying.balanceOf(address(this)), N * 3, "control redeem pays 1000");
        assertEq(underlying.balanceOf(address(controlIsland)), 0, "control island empty");

        emit log_named_uint("redeemed underlying", N);
    }
}
