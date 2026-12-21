// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ERC4626ViewAdjustor.toNominal
// calls convertToAssets and toReal calls convertToShares, the pair Burve shipped in
// commit c14995d. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the deposit it runs.
import "../patch/src/test/56951-h-2-incorrect-implementation-of-erc4626viewadjustor-sherlock.sol";

// Patch verification for finding 56951 (ERC4626ViewAdjustor swaps toNominal and toReal).
// The control (the depositor is overcharged on the original code) is the PoC's own test,
// test/56951-h-2-incorrect-implementation-of-erc4626viewadjustor-sherlock_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56951PatchTest is Test {
    uint256 internal constant NOMINAL = 100 ether;
    uint256 internal constant FAIR = 90909090909090909090;
    uint256 internal constant FUNDED = 110 ether;

    /// Same deposit, patched adjustor: toReal returns the fair share amount, so the
    /// run's check that it was charged the buggy 110 stETH fails and nothing is taken.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        Surplus surplus = e.surplus();
        Pool pool = e.pool();

        assertEq(token.balanceOf(address(e)), FUNDED, "setup: depositor funded");
        assertEq(token.balanceOf(address(surplus)), 0, "setup: surplus empty");

        vm.expectRevert(bytes("charged"));
        e.run();

        // The run was rolled back: the depositor still holds the 110 stETH, the
        // surplus holder is empty, and the pool credited nothing.
        assertEq(token.balanceOf(address(e)), FUNDED, "depositor keeps 110 stETH");
        assertEq(token.balanceOf(address(surplus)), 0, "no uncredited surplus");
        assertEq(token.balanceOf(address(pool)), 0, "pool holds nothing");
        assertEq(pool.credited(), 0, "no credit booked");
        console2.log("patched depositor stETH");
        console2.log(token.balanceOf(address(e)));
    }

    /// Honest conversions and a deposit through the patched adjustor still work:
    /// toReal charges convertToShares, toNominal prices those shares as assets, and
    /// the pool pulls only the fair amount.
    function test_patched_conversionsAndDepositStillWork() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        ERC4626ViewAdjustor adjustor = e.adjustor();
        Pool pool = e.pool();
        Surplus surplus = e.surplus();

        uint256 real = adjustor.toReal(address(token), NOMINAL, false);
        assertEq(real, FAIR, "toReal is convertToShares");
        assertEq(real, NOMINAL * 1000 / 1100, "fair share of 100 nominal");
        assertLt(real, FUNDED, "fair charge is below the buggy 110");

        uint256 nominalBack = adjustor.toNominal(address(token), real, false);
        assertEq(nominalBack, real * 1100 / 1000, "toNominal is convertToAssets");

        vm.prank(address(e));
        (uint256 charged, uint256 fair) = pool.deposit(NOMINAL);
        assertEq(charged, FAIR, "deposit charges the fair amount");
        assertEq(fair, FAIR, "fair credit");
        assertEq(pool.credited(), FAIR, "position credited the fair amount");
        assertEq(token.balanceOf(address(e)), FUNDED - FAIR, "depositor keeps the unused stETH");
        assertEq(token.balanceOf(address(surplus)), 0, "no surplus skimmed");
        assertEq(token.balanceOf(address(pool)), FAIR, "pool holds the fair deposit");
        console2.log("patched deposit charged");
        console2.log(charged);
    }
}
