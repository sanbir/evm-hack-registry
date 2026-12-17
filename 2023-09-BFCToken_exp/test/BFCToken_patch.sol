// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./2023-09-BFCToken.sol"; // BFCTokenExploit: the same attack the EVM Playground runs

// Patch verification for the BFCToken (BSC, Sept 2023) pool-burn drain.
//
// The fix (patch/fix.diff): on a sell, BFCToken._transfer() still clears the pending
// `lastTx` and arms the next one, but no longer moves `lastTx` BFC from the
// BUSDT/BFC pair to the dead address, no longer lowers `_totalSupply` for it and no
// longer calls `pair.sync()`. The patched runtime in patch/runtime/<address>.hex is
// the patched source (patch/src/BFCToken.sol) compiled with the on-chain contract's
// exact compiler settings, immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in
// "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2023-09-BFCToken_exp --match-path test/BFCToken_patch.sol -vv

contract BFCTokenPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x595eac4a0ce9b7175a99094680fbe55a774b5464.hex";

    IERC20 constant BFC_T = IERC20(0x595eac4A0CE9b7175a99094680fbe55A774B5464);
    IERC20 constant BUSDT_T = IERC20(0x55d398326f99059fF775485246999027B3197955);
    Uni_Pair_V2 constant PAIR = Uni_Pair_V2(0x71e1949A1180C0F945fe47C96f88b1a898760c05); // token0 BUSDT, token1 BFC
    Uni_Router_V2 constant ROUTER = Uni_Router_V2(0x10ED43C718714eb63d5aA57B78B54704E256024E);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 31_599_443);
        vm.label(address(BFC_T), "BFC");
        vm.label(address(BUSDT_T), "BUSDT");
        vm.label(address(PAIR), "BUSDT/BFC pair");
    }

    function _applyPatch() internal {
        vm.etch(address(BFC_T), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _reserves() internal view returns (uint256 rBUSDT, uint256 rBFC) {
        (uint112 r0, uint112 r1,) = PAIR.getReserves();
        return (r0, r1);
    }

    /// Control: on the original BFCToken the attack drains the pair's BUSDT for ~179.87 BNB.
    function test_vulnerable_exploitDrainsPool() public {
        uint256 pairBusdtBefore = BUSDT_T.balanceOf(address(PAIR));
        BFCTokenExploit exploit = new BFCTokenExploit();
        exploit.testExploit();
        emit log_named_decimal_uint("vulnerable: attacker BNB profit", address(exploit).balance, 18);
        emit log_named_decimal_uint("vulnerable: pair BUSDT before", pairBusdtBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair BUSDT after", BUSDT_T.balanceOf(address(PAIR)), 18);
        assertGt(address(exploit).balance, 170 ether, "vulnerable BFC: attacker walks off with ~179.87 BNB");
        assertLt(BUSDT_T.balanceOf(address(PAIR)), 1e18, "pair left with dust BUSDT");
    }

    /// The patched BFCToken: the same attack cannot repay its flash swap, the whole
    /// transaction reverts and the pair keeps its reserves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (uint256 rBUSDT, uint256 rBFC) = _reserves();
        uint256 pairBusdtBefore = BUSDT_T.balanceOf(address(PAIR));
        uint256 pairBfcBefore = BFC_T.balanceOf(address(PAIR));
        BFCTokenExploit exploit = new BFCTokenExploit();

        vm.expectRevert(bytes("BEP20: transfer amount exceeds balance"));
        exploit.testExploit();

        (uint256 rBUSDT2, uint256 rBFC2) = _reserves();
        emit log_named_decimal_uint("patched: pair BUSDT reserve after", rBUSDT2, 18);
        emit log_named_decimal_uint("patched: pair BFC reserve after", rBFC2, 18);
        assertEq(rBUSDT2, rBUSDT, "BUSDT reserve unchanged");
        assertEq(rBFC2, rBFC, "BFC reserve unchanged");
        assertEq(BUSDT_T.balanceOf(address(PAIR)), pairBusdtBefore, "pair keeps its BUSDT");
        assertEq(BFC_T.balanceOf(address(PAIR)), pairBfcBefore, "pair keeps its BFC");
        assertEq(address(exploit).balance, 0, "attacker gains nothing");
    }

    /// The token still trades: buys and sells through the router work, a sell still pays
    /// the 0.5% burn fee and 2.5% tax, and the next sell no longer deletes BFC from the pair.
    function test_patched_sellsNoLongerBurnFromPool() public {
        _applyPatch();
        address alice = makeAddr("alice");
        deal(address(BUSDT_T), alice, 1_000 * 1e18);

        vm.startPrank(alice, alice);
        BUSDT_T.approve(address(ROUTER), type(uint256).max);
        BFC_T.approve(address(ROUTER), type(uint256).max);
        address[] memory path = new address[](2);
        path[0] = address(BUSDT_T);
        path[1] = address(BFC_T);
        ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(1_000 * 1e18, 0, path, alice, block.timestamp);
        uint256 bought = BFC_T.balanceOf(alice);
        assertGt(bought, 0, "buy works");

        path[0] = address(BFC_T);
        path[1] = address(BUSDT_T);
        // First sell arms lastTx (2% of the amount), as on the original code.
        ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(bought / 2, 0, path, alice, block.timestamp);
        uint256 busdtAfterFirstSell = BUSDT_T.balanceOf(alice);
        assertGt(busdtAfterFirstSell, 0, "sell pays out BUSDT");

        // Second sell: on the original code this burned the armed lastTx out of the pair
        // and synced its reserve down. Patched, only the seller's own 0.5% burn fee is burned.
        (, uint256 rBFC) = _reserves();
        uint256 supplyBefore = BFC_T.totalSupply();
        uint256 amount = BFC_T.balanceOf(alice);
        ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(amount, 0, path, alice, block.timestamp);
        vm.stopPrank();

        (, uint256 rBFC2) = _reserves();
        uint256 burned = supplyBefore - BFC_T.totalSupply();
        emit log_named_decimal_uint("patched: second sell amount (BFC)", amount, 18);
        emit log_named_decimal_uint("patched: BFC burned by the second sell", burned, 18);
        emit log_named_decimal_uint("patched: pair BFC reserve before second sell", rBFC, 18);
        emit log_named_decimal_uint("patched: pair BFC reserve after second sell", rBFC2, 18);
        assertEq(burned, amount * 5 / 1000, "only the seller's 0.5% burn fee is burned");
        assertGt(rBFC2, rBFC, "the pair's BFC reserve grows by the sold BFC, nothing is deleted");
        assertGt(BUSDT_T.balanceOf(alice), busdtAfterFirstSell, "second sell pays out BUSDT");
    }
}
