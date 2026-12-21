// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// Patched Burve.mint pulls uint256(liq) underlying from the caller onto the island
// before island.mint. BurveFixed in this copy is the original control and is unchanged.
import "../patch/src/test/55212-h-01-missing-transfer-of-tokens-before-islandmint-pashov-aud.sol";

// Patch verification for finding 55212 (Burve.mint calls island.mint with nothing transferred).
// The control on the original code is the PoC's own test,
// test/55212-h-01-missing-transfer-of-tokens-before-islandmint-pashov-aud_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55212PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 internal constant N = 1000 ether;

    /// Same run, patched Burve: the caller has no allowance, so the pull reverts and
    /// the funding inside run() is rolled back. Replaying the mint against the funded
    /// attacker still moves nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token underlying = e.underlying();
        Island island = e.island();
        Burve burve = e.burve();

        vm.expectRevert(bytes("allowance"));
        e.run();

        assertEq(e.shares(), 0, "no shares recorded");
        assertEq(island.balanceOf(ATTACKER), 0, "attacker received no ILP");
        assertEq(island.totalSupply(), 0, "no shares minted");
        assertEq(underlying.balanceOf(address(island)), 0, "island holds 0");
        assertEq(underlying.balanceOf(ATTACKER), 0, "funding rolled back");
        assertEq(underlying.totalSupply(), 0, "no underlying left outstanding");

        underlying.mint(ATTACKER, N);
        vm.expectRevert(bytes("allowance"));
        burve.mint(ATTACKER, uint128(N));

        assertEq(underlying.balanceOf(ATTACKER), N, "attacker still holds 1000");
        assertEq(underlying.balanceOf(address(island)), 0, "island still empty");
        assertEq(island.balanceOf(ATTACKER), 0, "still no ILP");
        assertEq(island.lastRangeBalance(), 0, "mintRange never ran");

        emit log_named_uint("patched attacker underlying kept", underlying.balanceOf(ATTACKER));
        emit log_named_uint("patched island underlying", underlying.balanceOf(address(island)));
        emit log_named_uint("patched attacker ILP", island.balanceOf(ATTACKER));
    }

    /// An approved caller pays uint256(liq) onto the island, then shares are minted to
    /// the recipient. A second mint pulls the same amount again.
    function test_patched_callerPaysBeforeShares() public {
        Token underlying = new Token();
        Island island = new Island(underlying);
        Burve burve = new Burve(island);
        address recipient = address(0xBEEF);

        underlying.mint(address(this), N);
        underlying.approve(address(burve), N);
        burve.mint(recipient, uint128(N));

        assertEq(island.balanceOf(recipient), N, "recipient shares");
        assertEq(island.balanceOf(address(this)), 0, "payer receives no shares");
        assertEq(underlying.balanceOf(address(this)), 0, "payer paid N");
        assertEq(underlying.balanceOf(address(island)), N, "island received N");
        assertEq(island.lastRangeBalance(), N, "mintRange saw the payment");
        assertEq(island.lastRecipient(), recipient, "range recipient");
        assertEq(island.lastLiqAmount(), uint128(N), "range liquidity");
        assertEq(island.totalSupply(), N, "supply");

        underlying.mint(address(this), N);
        underlying.approve(address(burve), N);
        burve.mint(address(this), uint128(N));

        assertEq(underlying.balanceOf(address(this)), 0, "second payment");
        assertEq(underlying.balanceOf(address(island)), 2 * N, "island holds both payments");
        assertEq(island.balanceOf(address(this)), N, "payer shares");
        assertEq(island.balanceOf(recipient), N, "first recipient unchanged");
        assertEq(island.totalSupply(), 2 * N, "supply");
        assertEq(island.lastRangeBalance(), 2 * N, "mintRange saw the new balance");

        emit log_named_uint("patched paid", N);
        emit log_named_uint("patched island underlying after two mints", underlying.balanceOf(address(island)));
        emit log_named_uint("patched supply", island.totalSupply());
    }
}
