// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {BonfireForcedSeller} from "./BonfireSwap_exp.sol";

// Patch verification for the BonfireSwap router (BSC, Sep 2026) arbitrary-`from` force-sell.
//
// The fix (patch/fix.diff): transfer() and loggedTransfer() require msg.sender == to before
// pulling `to`'s BONFIRE with the router's allowance. simpleTransfer() / simpleLoggedTransfer()
// call them internally and inherit the check. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the on-chain
// contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-09-BonfireSwap_exp -vv

interface IBonfireToken {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
}

interface IBonfireRouter {
    function transfer(address to, uint256 amountAIn, address beneficiary, uint256 deadline)
        external
        returns (uint256 amountAOut, uint256 amountBOut);
    function simpleTransfer(address to, uint256 amountAIn, address beneficiary)
        external
        returns (uint256 amountAOut, uint256 amountBOut);
    function loggedTransfer(address to, uint256 amountAIn, address beneficiary, uint256 deadline, string memory purpose)
        external
        returns (uint256 amountAOut, uint256 amountBOut);
}

contract BonfireSwapPatchTest is Test {
    address constant ROUTER = 0x17e801E17CeFC6334059189c178D4783830E03D3;
    address constant PAIR = 0xD3F478F0d5E98b01f757bc6cB54Db4C00b9838f2;
    IBonfireToken constant TOKEN = IBonfireToken(0x5e90253fbae4Dab78aa351f4E6fed08A64AB5590);
    string constant PATCHED_RUNTIME = "patch/runtime/0x17e801e17cefc6334059189c178d4783830e03d3.hex";

    BonfireForcedSeller attacker;
    address attackerEOA = makeAddr("attackerEOA");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 122003953); // same fork block as the PoC
        attacker = new BonfireForcedSeller();
        vm.label(ROUTER, "BonfireSwap");
        vm.label(address(TOKEN), "BONFIRE");
        vm.label(PAIR, "BONFIRE/WBNB pair");
    }

    function _applyPatch() internal {
        vm.etch(ROUTER, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    // The PoC's exact drain sequence (5 largest real victims, real in-trace chunk sizes).
    function _sequence() internal pure returns (address[] memory calls, uint256[] memory amounts) {
        calls = new address[](6);
        amounts = new uint256[](6);
        calls[0] = 0xefF2FC4E3145f58F534d68A36Bcd3085Be6a4096; amounts[0] = 2644176000944142651753;
        calls[1] = 0xefF2FC4E3145f58F534d68A36Bcd3085Be6a4096; amounts[1] = 2644928766184339197335;
        calls[2] = 0xB5FA67EaA51b82dcf807021714af6E9469a8C60a; amounts[2] = 35793541251552693748;
        calls[3] = 0x0e209754d8Ad3d277f94288a5FC10854e11e9636; amounts[3] = 8914921028910356181;
        calls[4] = 0x7a8A1060CC281D0263Dc45B0ff5B98a6cD3b9Acd; amounts[4] = 8879656371956250055;
        calls[5] = 0x1Aa7202824a667783Be76b64d4d38a74a322f604; amounts[5] = 8844138239216892382;
    }

    function _balances(address[] memory who) internal view returns (uint256[] memory bals) {
        bals = new uint256[](who.length);
        for (uint256 i = 0; i < who.length; i++) bals[i] = TOKEN.balanceOf(who[i]);
    }

    /// Control: on the original router the same attack drains the holders and sells for BNB.
    function test_vulnerable_drainsApprovedHolders() public {
        (address[] memory calls, uint256[] memory amounts) = _sequence();
        uint256 topBefore = TOKEN.balanceOf(calls[0]);

        vm.prank(attackerEOA, attackerEOA);
        uint256 gained = attacker.drain(calls, amounts);

        emit log_named_decimal_uint("vulnerable: BNB gained by attacker", gained, 18);
        emit log_named_decimal_uint("vulnerable: largest victim lost BONFIRE", topBefore - TOKEN.balanceOf(calls[0]), 18);
        assertGt(gained, 40 ether, "original router: attacker realizes the bulk of the drain");
        assertLt(TOKEN.balanceOf(calls[0]), topBefore - 5000e18, "original router: largest victim drained");
    }

    /// The patched router: the same attack reverts on its first pull; no holder loses anything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (address[] memory calls, uint256[] memory amounts) = _sequence();
        uint256[] memory before = _balances(calls);
        uint256 pairBefore = TOKEN.balanceOf(PAIR);
        uint256 bnbBefore = address(attacker).balance;
        for (uint256 i = 0; i < calls.length; i++) {
            assertGt(TOKEN.allowance(calls[i], ROUTER), 0, "victim still has its standing allowance");
        }

        vm.prank(attackerEOA, attackerEOA);
        vm.expectRevert(bytes("BonfireSwap: FORBIDDEN"));
        attacker.drain(calls, amounts);

        uint256[] memory afterBals = _balances(calls);
        for (uint256 i = 0; i < calls.length; i++) {
            assertEq(afterBals[i], before[i], "victim BONFIRE untouched");
        }
        assertEq(TOKEN.balanceOf(address(attacker)), 0, "attacker collected no BONFIRE");
        assertEq(address(attacker).balance, bnbBefore, "attacker gained no BNB");
        assertEq(TOKEN.balanceOf(PAIR), pairBefore, "pair balance unchanged");
        emit log_named_decimal_uint("patched: largest victim BONFIRE (unchanged)", afterBals[0], 18);
        emit log_named_decimal_uint("patched: attacker BNB gained", address(attacker).balance - bnbBefore, 18);
    }

    /// The sibling entry points are closed too: a third party cannot pull through
    /// simpleTransfer() or loggedTransfer() either.
    function test_patched_siblingEntryPointsBlocked() public {
        _applyPatch();
        address victim = 0xB5FA67EaA51b82dcf807021714af6E9469a8C60a;
        uint256 before = TOKEN.balanceOf(victim);

        vm.prank(attackerEOA, attackerEOA);
        vm.expectRevert(bytes("BonfireSwap: FORBIDDEN"));
        IBonfireRouter(ROUTER).simpleTransfer(victim, 10e18, attackerEOA);

        vm.prank(attackerEOA, attackerEOA);
        vm.expectRevert(bytes("BonfireSwap: FORBIDDEN"));
        IBonfireRouter(ROUTER).loggedTransfer(victim, 10e18, attackerEOA, block.timestamp, "x");

        assertEq(TOKEN.balanceOf(victim), before, "victim BONFIRE untouched");
    }

    /// The patch keeps the intended flow: a holder can still push their OWN tokens through
    /// transfer() / simpleTransfer() and have the skim paid to a beneficiary of their choice.
    function test_patched_holderCanTransferOwnTokens() public {
        _applyPatch();
        address holder = 0xefF2FC4E3145f58F534d68A36Bcd3085Be6a4096; // largest victim; standing allowance to the router
        address beneficiary = makeAddr("beneficiary");
        uint256 amount = 100e18;
        uint256 holderBefore = TOKEN.balanceOf(holder);
        assertGe(holderBefore, 2 * amount, "holder has the tokens");

        vm.prank(holder, holder);
        IBonfireRouter(ROUTER).transfer(holder, amount, beneficiary, block.timestamp);
        uint256 afterFirst = TOKEN.balanceOf(beneficiary);
        emit log_named_decimal_uint("patched: holder push 1 -> beneficiary BONFIRE", afterFirst, 18);
        assertGt(afterFirst, 0, "skim paid the beneficiary");

        vm.prank(holder, holder);
        IBonfireRouter(ROUTER).simpleTransfer(holder, amount, beneficiary);
        emit log_named_decimal_uint("patched: holder push 2 -> beneficiary BONFIRE", TOKEN.balanceOf(beneficiary), 18);
        assertGt(TOKEN.balanceOf(beneficiary), afterFirst, "simpleTransfer still works for the holder");

        // Reflection makes balances drift slightly, but the holder paid roughly 2 * amount.
        assertLt(TOKEN.balanceOf(holder), holderBefore - amount, "holder's own tokens were pushed");
    }
}
