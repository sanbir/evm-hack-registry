// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RToken.burn transfers
// amountScaled = amount.rayMul(index) to the receiver and returns it as the underlying
// paid. Everything else is byte-for-byte the vulnerable file, including the Exploit and
// the run it performs.
import "../patch/src/test/57190-rtoken-is-not-interest-bearing-due-to-broken-liquidity-index.sol";

// Patch verification for finding 57190 (RToken.burn pays principal and strands interest).
// The control (the bug on the original code) is the PoC's own test,
// test/57190-rtoken-is-not-interest-bearing-due-to-broken-liquidity-index_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57190PatchTest is Test {
    /// Same run, patched RToken: burn pays 2000, so the PoC's check that 1000 of
    /// interest stays stuck in RToken fails and the run reverts. The depositor's full
    /// claim is then paid by the same burn call.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        RToken rtoken = e.rtoken();
        assertEq(asset.balanceOf(address(rtoken)), 2000 ether, "setup: principal + interest");
        assertEq(rtoken.balanceOf(address(e)), 1000 ether, "setup: 1000 RToken");

        vm.expectRevert(bytes("interest stuck"));
        e.run();

        // The revert rolled the run back: nothing was paid short.
        assertEq(asset.balanceOf(address(rtoken)), 2000 ether, "rolled back");
        assertEq(asset.balanceOf(address(e)), 0, "nothing paid short");

        // The same burn (1000 RToken at index 2e27) now pays principal + interest.
        (uint256 burned,, uint256 paid) = rtoken.burn(address(e), address(e), 1000 ether, 2e27);
        assertEq(burned, 1000 ether, "RToken burned");
        assertEq(paid, 2000 ether, "underlying paid");
        assertEq(rtoken.amountScaledSeen(), 2000 ether, "scaled");
        assertEq(asset.balanceOf(address(e)), 2000 ether, "depositor gets 2000");
        assertEq(asset.balanceOf(address(rtoken)), 0, "no interest stranded");
        assertEq(rtoken.balanceOf(address(e)), 0, "RToken fully burned");
    }

    /// Honest withdrawals still work: a partial burn at index 1.5e27 pays 1.5x, a burn
    /// at index 1e27 pays 1:1, an over-large amount is capped to the balance, and a
    /// zero burn is a no-op.
    function test_patched_partialBurnsPayPrincipalPlusInterest() public {
        Asset asset = new Asset();
        RToken rtoken = new RToken(asset);
        address user = address(0xBEEF);
        rtoken.mint(user, 1000 ether);
        asset.mint(address(rtoken), 1500 ether);

        (uint256 burned, uint256 supply, uint256 paid) = rtoken.burn(user, user, 400 ether, 1.5e27);
        assertEq(burned, 400 ether, "burned 400");
        assertEq(supply, 600 ether, "supply 600");
        assertEq(paid, 600 ether, "paid 600");
        assertEq(asset.balanceOf(user), 600 ether, "user got 600");

        // Amount above the balance is capped: 600 RToken left at 1.5e27 = 900.
        (burned, supply, paid) = rtoken.burn(user, user, 10_000 ether, 1.5e27);
        assertEq(burned, 600 ether, "capped to balance");
        assertEq(supply, 0, "supply 0");
        assertEq(paid, 900 ether, "paid 900");
        assertEq(asset.balanceOf(user), 1500 ether, "user got 1500 in total");
        assertEq(asset.balanceOf(address(rtoken)), 0, "pool paid out exactly");

        // At index 1e27 there is no interest: 1:1.
        rtoken.mint(user, 100 ether);
        asset.mint(address(rtoken), 100 ether);
        (, , paid) = rtoken.burn(user, user, 100 ether, 1e27);
        assertEq(paid, 100 ether, "1:1 at index 1");

        // Zero burn is a no-op.
        (burned, supply, paid) = rtoken.burn(user, user, 0, 2e27);
        assertEq(burned + supply + paid, 0, "zero burn");
    }
}
