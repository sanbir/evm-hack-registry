// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): payInterestInternal now
// requires comptroller.isRedeemAllowed(market, payer, interestTokens) == 0 before it
// reduces the payer's cToken balance, the check Hexens recommended for FNG-17.
// Everything else is the vulnerable file, including the Exploit and the attack it runs.
import {
    CErc20InterestMarket,
    Comptroller,
    Dai,
    Exploit
} from "../patch/src/test/62380-fng-17-cerc20interestmarket-collateral-can-be-directly-used.sol";

// Patch verification for finding 62380 (Fungify FNG-17).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62380-fng-17-cerc20interestmarket-collateral-can-be-directly-used_exp.sol.
//
// Run: forge test --offline -vv
contract Finding62380PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    function _market() internal returns (Dai dai, CErc20InterestMarket market) {
        dai = new Dai();
        Comptroller comptroller = new Comptroller();
        market = new CErc20InterestMarket(dai, comptroller);
        dai.mint(address(market), 100 ether);
    }

    /// Same attack, patched market: paying 10 ether of interest out of the 10 ether of
    /// collateral that backs the 8.5 DAI borrow fails the redeem check, so run() reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        address daiAddr = vm.computeCreateAddress(address(e), 1);
        address marketAddr = vm.computeCreateAddress(address(e), 3);

        vm.expectRevert(bytes("redeem not allowed"));
        e.run();

        // The whole run is rolled back: no market, no DAI paid out, no bad debt recorded.
        assertEq(address(e.market()), address(0), "nothing persisted");
        assertEq(marketAddr.code.length, 0, "market rolled back");
        assertEq(daiAddr.code.length, 0, "DAI rolled back");

        // The same steps one by one on a patched market: the borrow is allowed, the
        // interest payment from its collateral is not.
        (Dai dai, CErc20InterestMarket market) = _market();
        market.mintCollateral(address(this), 10 ether);
        market.borrow(8.5 ether, ATTACKER);

        vm.expectRevert(bytes("redeem not allowed"));
        market.repayBorrowBehalf(address(market), address(this), 10 ether);

        assertEq(market.accountTokens(address(this)), 10 ether, "collateral kept");
        assertEq(market.borrowBalance(address(this)), 8.5 ether, "borrow still backed");
        assertEq(market.badDebt(), 0, "no bad debt");
        assertEq(dai.balanceOf(ATTACKER), 8.5 ether, "only the legitimate borrow was paid out");
    }

    /// A payer whose collateral covers the borrow after the payment still pays interest
    /// from its cToken balance, as before.
    function test_patched_interestPaidFromSurplusCollateral() public {
        (, CErc20InterestMarket market) = _market();
        market.mintCollateral(address(this), 20 ether);
        market.borrow(8.5 ether, address(this));

        // 20 - 5 = 15 ether left; 15 * 85% = 12.75 >= 8.5, so the payment is allowed.
        market.repayBorrowBehalf(address(market), address(this), 5 ether);

        assertEq(market.accountTokens(address(this)), 15 ether, "5 ether of cTokens paid");
        assertEq(market.accountTokens(address(market)), 5 ether, "market holds the paid cTokens");
        assertEq(market.totalSupply(), 20 ether, "no virtual supply to burn");
        assertEq(market.badDebt(), 0, "no bad debt");
    }

    /// A payer with no borrow can spend its whole balance on interest.
    function test_patched_interestPaidWithoutBorrow() public {
        (, CErc20InterestMarket market) = _market();
        market.mintCollateral(address(this), 10 ether);

        market.repayBorrowBehalf(address(market), address(this), 10 ether);

        assertEq(market.accountTokens(address(this)), 0, "whole balance paid");
        assertEq(market.accountTokens(address(market)), 10 ether, "market holds the paid cTokens");
        assertEq(market.badDebt(), 0, "no bad debt");
    }

    /// The boundary: a payment that would leave collateral just short of the borrow is
    /// rejected (20 - 11 = 9 ether; 9 * 85% = 7.65 < 8.5).
    function test_patched_paymentThatWouldUndercollateralizeReverts() public {
        (, CErc20InterestMarket market) = _market();
        market.mintCollateral(address(this), 20 ether);
        market.borrow(8.5 ether, address(this));

        vm.expectRevert(bytes("redeem not allowed"));
        market.repayBorrowBehalf(address(market), address(this), 11 ether);

        assertEq(market.accountTokens(address(this)), 20 ether, "collateral unchanged");
        assertEq(market.badDebt(), 0, "no bad debt");
    }
}
