// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.19;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {SecuredFiExploit} from "./SecuredFi_exp.sol";

// Patch test for the Secured Finance incident: OrderActionLogic (the library the WBTC
// LendingMarket delegatecalls for executeOrder / cancelOrder / cleanUpOrders) with the
// protocol's fix commit 5bb5128 to the inlined OrderStatisticsTreeLib etched over it.
contract SecuredFi_patch is Test {
    address internal constant CTRL = 0x35e9D8e0223A75E51a67aa731127C91Ea0779Fe2;
    address internal constant VAULT = 0xB74749b2213916b1dA3b869E41c7c57f1db69393;
    IERC20 internal constant WBTC = IERC20(0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599);
    address internal constant ORDER_ACTION_LOGIC = 0x41eb72013fD9B65fB9b9bBfA36894ca3a630750B;
    string internal constant PATCHED_RUNTIME = "patch/runtime/0x41eb72013fd9b65fb9b9bbfa36894ca3a630750b.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 25_914_191);
        vm.roll(25_914_192);
        vm.warp(1_788_648_191);
    }

    function _applyPatch() internal {
        vm.etch(ORDER_ACTION_LOGIC, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function test_vulnerable_drainsVaultWbtc() public {
        SecuredFiExploit exploit = new SecuredFiExploit();
        uint256 vaultBefore = WBTC.balanceOf(VAULT);
        exploit.attack();
        emit log_named_decimal_uint("vault WBTC before", vaultBefore, 8);
        emit log_named_decimal_uint("vault WBTC after", WBTC.balanceOf(VAULT), 8);
        emit log_named_decimal_uint("attacker WBTC", WBTC.balanceOf(address(exploit)), 8);
        assertGt(WBTC.balanceOf(address(exploit)), 0.5e8);
    }

    function test_patched_exploitBlocked() public {
        _applyPatch();
        SecuredFiExploit exploit = new SecuredFiExploit();
        uint256 vaultBefore = WBTC.balanceOf(VAULT);
        emit log_named_decimal_uint("vault WBTC before", vaultBefore, 8);
        try exploit.attack() {
            emit log("attack completed");
        } catch (bytes memory err) {
            emit log("attack reverted");
            emit log_bytes(err);
        }
        emit log_named_decimal_uint("vault WBTC after", WBTC.balanceOf(VAULT), 8);
        emit log_named_decimal_uint("attacker WBTC", WBTC.balanceOf(address(exploit)), 8);
        assertEq(WBTC.balanceOf(address(exploit)), 0, "no WBTC kept");
        assertEq(WBTC.balanceOf(VAULT), vaultBefore, "vault keeps its WBTC");
    }
}
