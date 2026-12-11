// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LendingPool.withdrawFromVault
// forwards everything it withdrew from the curve vault to the RToken and no longer skims
// share-price yield out of that amount. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/66181-h-19-users-may-fail-to-withdraw-from-lending-pool-pashov-aud.sol";

// Patch verification for finding 66181 (Pashov H-19, Regnum Aurum: users may fail to
// withdraw from the lending pool). The control (the withdrawal fails on the original code)
// is the PoC's own test, test/66181-h-19-users-may-fail-to-withdraw-from-lending-pool-pashov-aud_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66181PatchTest is Test {
    address internal constant LENDER = address(uint160(0x1E4D));

    /// Same run, patched pool: the RToken receives the full 60 shortfall, so the 100
    /// withdrawal is paid and the exploit's check that it failed reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Cash token = e.token();
        CurveVault curve = e.curve();
        RToken rtoken = e.rtoken();
        LendingPool pool = e.pool();

        vm.expectRevert(bytes("withdrawal paid"));
        e.run();

        // The run was rolled back: nothing was skimmed.
        assertEq(pool.unclaimedRewards(), 0, "no skim booked");
        assertEq(token.balanceOf(address(pool)), 0, "pool holds nothing");

        // The same state and calls, outside the exploit's assertions: the lender is paid in full.
        token.mint(address(rtoken), 40 ether);
        token.mint(address(curve), 60 ether);
        assertEq(curve.pricePerShare(true), 1.2 ether, "share price above lastSharePrice");
        assertEq(pool.lastSharePrice(), 1 ether, "lastSharePrice");
        pool.ensureLiquidity(100 ether);
        assertEq(token.balanceOf(address(rtoken)), 100 ether, "RToken got the full 60");
        rtoken.pay(LENDER, 100 ether);
        assertEq(token.balanceOf(LENDER), 100 ether, "lender paid in full");
        assertEq(token.balanceOf(address(rtoken)), 0, "RToken paid out");
        assertEq(pool.unclaimedRewards(), 0, "no yield taken from the withdrawal");
        assertEq(token.balanceOf(address(pool)), 0, "nothing stuck in the pool");
        console2.log("lender received");
        console2.log(token.balanceOf(LENDER));
    }

    /// The patched pool still serves withdrawals: it pulls exactly the shortfall, the
    /// vault keeps any surplus (the yield) for a later harvest, and a flat share price
    /// behaves the same.
    function test_patched_ensureLiquidityPaysShortfallAndLeavesSurplus() public {
        Exploit e = new Exploit();
        Cash token = e.token();
        CurveVault curve = e.curve();
        RToken rtoken = e.rtoken();
        LendingPool pool = e.pool();

        // Vault holds more than the shortfall: 72 at a 1.2 share price (yield on top of principal).
        token.mint(address(rtoken), 40 ether);
        token.mint(address(curve), 72 ether);
        pool.ensureLiquidity(100 ether);
        assertEq(token.balanceOf(address(rtoken)), 100 ether, "RToken topped up to 100");
        assertEq(token.balanceOf(address(curve)), 12 ether, "surplus stays in the vault");
        assertEq(token.balanceOf(address(pool)), 0, "pool forwards everything");
        assertEq(pool.unclaimedRewards(), 0, "no yield taken from the withdrawal");
        assertEq(pool.lastSharePrice(), 1 ether, "lastSharePrice untouched: yield still measurable");
        rtoken.pay(LENDER, 100 ether);
        assertEq(token.balanceOf(LENDER), 100 ether, "lender paid");

        // Flat share price (CurveVault.price is slot 1): with 10 in the RToken and 20 in the
        // vault, a 30 withdrawal pulls the 20 shortfall and is paid.
        vm.store(address(curve), bytes32(uint256(1)), bytes32(uint256(1 ether)));
        assertEq(curve.pricePerShare(true), 1 ether, "flat price");
        token.mint(address(rtoken), 10 ether);
        token.mint(address(curve), 8 ether); // 12 left over + 8 = 20
        pool.ensureLiquidity(30 ether);
        assertEq(token.balanceOf(address(rtoken)), 30 ether, "RToken topped up to 30");
        assertEq(token.balanceOf(address(curve)), 0, "vault paid the 20 shortfall");
        rtoken.pay(LENDER, 30 ether);
        assertEq(token.balanceOf(LENDER), 130 ether, "second lender withdrawal paid");
    }
}
