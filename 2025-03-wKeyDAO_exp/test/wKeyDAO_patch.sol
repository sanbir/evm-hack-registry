// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "../basetest.sol";
import {IERC20} from "../interface.sol";
import {Attacker, wKeyDaoSell, BUSD, wKeyDAO} from "./wKeyDAO_exp.sol";

// Patch verification for the wKeyDAO / WebKeyProSales presale (Mar 2025).
//
// The fix (patch/fix.diff): buy() values the `immediateReleaseTokens` it is about to mint at
// WKEY's main PancakeSwap pair (the pool the WKEY token names as mainPair()) and reverts with
// "Price below market" when the fixed `currentSaleInfo.price` does not cover that value.
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground runs
// in "Patched" mode. It is etched over the WebKeyProSales implementation behind the
// wKeyDaoSell proxy.
//
// Run offline: _shared/run_poc.sh 2025-03-wKeyDAO_exp --match-path test/wKeyDAO_patch.sol -vv

interface IWebKeyProSales {
    function buy() external;
    function currentSaleInfo()
        external
        view
        returns (
            uint256 price,
            uint256 totalTokens,
            uint256 immediateReleaseTokens,
            uint256 available,
            uint256 initialAvailable,
            uint256 timestamp,
            address operator
        );
}

interface IWKEY {
    function mainPair() external view returns (address);
    function totalSupply() external view returns (uint256);
}

interface IPair {
    function getReserves() external view returns (uint112, uint112, uint32);
    function token0() external view returns (address);
}

contract WKeyDAOPatchTest is Test {
    address constant SALES_IMPL = 0xC39c54868a4f842b02A99339f4a57a44EfC310b8; // WebKeyProSales implementation
    string constant PATCHED_RUNTIME = "patch/runtime/0xc39c54868a4f842b02a99339f4a57a44efc310b8.hex";
    uint256 constant PRICE_SLOT = 156; // currentSaleInfo.price: after the OZ upgradeable bases (0-150) and usdt..daoReward (151-155); cast storage reads 1159e18 here at the fork block

    IWebKeyProSales constant SALE = IWebKeyProSales(wKeyDaoSell);
    address attacker = makeAddr("attacker");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 47_469_060 - 1);
        vm.label(wKeyDaoSell, "wKeyDaoSell (proxy)");
        vm.label(SALES_IMPL, "WebKeyProSales");
    }

    function _applyPatch() internal {
        vm.etch(SALES_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The fork state already holds code at the PoC's CREATE address (the original testPoC fails
    /// with CreateCollision), so the PoC's own Attacker is deployed with CREATE2 instead.
    function _deployAttacker() internal returns (Attacker) {
        return new Attacker{salt: bytes32(uint256(0x77))}();
    }

    function _available() internal view returns (uint256 a) {
        (,,, a,,,) = SALE.currentSaleInfo();
    }

    function _pair() internal view returns (address) {
        return IWKEY(wKeyDAO).mainPair();
    }

    /// Market value (BUSD wei) of `amount` WKEY at the main pair's reserves, as the fix computes it.
    function _marketValue(uint256 amount) internal view returns (uint256) {
        (uint112 r0, uint112 r1,) = IPair(_pair()).getReserves();
        (uint256 rWkey, uint256 rUsdt) = IPair(_pair()).token0() == wKeyDAO ? (uint256(r0), uint256(r1)) : (uint256(r1), uint256(r0));
        return amount * rUsdt / rWkey;
    }

    /// Control: on the original code the attack nets ~59,525 BUSD out of the WKEY/BUSD pool.
    function test_vulnerable_exploitProfits() public {
        uint256 poolBefore = IERC20(BUSD).balanceOf(_pair());
        Attacker attc = _deployAttacker();
        vm.prank(attacker);
        attc.fire();
        uint256 profit = IERC20(BUSD).balanceOf(address(attc));
        emit log_named_decimal_uint("vulnerable: attacker profit (BUSD)", profit, 18);
        emit log_named_decimal_uint("vulnerable: pool BUSD lost", poolBefore - IERC20(BUSD).balanceOf(_pair()), 18);
        emit log_named_uint("vulnerable: sales left", _available());
        assertGt(profit, 59_000e18, "vulnerable presale should be arbitraged");
        assertEq(_available(), 62, "5 buys went through");
    }

    /// The patched contract: the same attack reverts on its first buy(); nothing is minted or drained.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 poolBefore = IERC20(BUSD).balanceOf(_pair());
        uint256 supplyBefore = IWKEY(wKeyDAO).totalSupply();
        (uint256 price,, uint256 immediate,,,,) = SALE.currentSaleInfo();
        emit log_named_decimal_uint("sale price (BUSD)", price, 18);
        emit log_named_decimal_uint("market value of the released WKEY (BUSD)", _marketValue(immediate), 18);

        Attacker attc = _deployAttacker();
        vm.prank(attacker);
        vm.expectRevert(bytes("Price below market"));
        attc.fire();

        emit log_named_decimal_uint("patched: attacker BUSD", IERC20(BUSD).balanceOf(address(attc)), 18);
        assertEq(IERC20(BUSD).balanceOf(address(attc)), 0, "attacker gains nothing");
        assertEq(IERC20(BUSD).balanceOf(_pair()), poolBefore, "pool keeps its BUSD");
        assertEq(IWKEY(wKeyDAO).totalSupply(), supplyBefore, "no WKEY minted");
        assertEq(_available(), 67, "no sale consumed");
    }

    /// The patch keeps the sale working: at a price that covers the market value of the released
    /// WKEY, an honest buyer pays, gets the 230 WKEY and a sale is consumed; one wei less reverts.
    function test_patched_buyAtMarketPriceStillWorks() public {
        _applyPatch();
        (, , uint256 immediate,,,,) = SALE.currentSaleInfo();
        uint256 fair = _marketValue(immediate);
        // Simulates the operator re-pricing the sale (setSaleInfo) at the market value.
        vm.store(wKeyDaoSell, bytes32(PRICE_SLOT), bytes32(fair - 1));

        address alice = makeAddr("alice");
        deal(BUSD, alice, fair);
        vm.startPrank(alice);
        IERC20(BUSD).approve(wKeyDaoSell, type(uint256).max);
        vm.expectRevert(bytes("Price below market"));
        SALE.buy();
        vm.stopPrank();

        vm.store(wKeyDaoSell, bytes32(PRICE_SLOT), bytes32(fair));
        vm.prank(alice);
        SALE.buy();

        emit log_named_decimal_uint("patched: price paid (BUSD)", fair, 18);
        emit log_named_decimal_uint("patched: WKEY received", IERC20(wKeyDAO).balanceOf(alice), 9);
        assertEq(IERC20(BUSD).balanceOf(alice), 0, "alice paid the sale price");
        assertEq(IERC20(wKeyDAO).balanceOf(alice), immediate, "alice got the immediate WKEY");
        assertEq(_available(), 66, "one sale consumed");
    }
}
