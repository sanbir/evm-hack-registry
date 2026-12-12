// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "./GDCToken_exp.sol";

// Patch verification for the GDCToken (Sep 2026) pair drain.
//
// The fix (patch/fix.diff): in GDCToken._update, a GDC transfer out of the pair to an
// address with a deposit record counts as an LP removal only when _isRemoveLiquidity()
// says it is one. The original `if (removeLPLiquidity > 0 || hasDepositRecord)` was
// always true for depositors, so any depositor could buy from the pair and the
// `BuyingProhibited` rule never applied to them.
//
// The patched runtime in patch/runtime/<address>.hex is patch/src/... compiled with the
// on-chain compiler settings (immutables carried over) by crypto-training's
// scripts/build-poc-patch.mjs; it is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-09-GDCToken_exp --match-path test/GDCToken_patch.sol -vv

interface IPancakePairLP is IERC20 {
    function burn(address to) external returns (uint256 amount0, uint256 amount1);
}

contract GDCTokenPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xe3342358e7ccbaebdd1139ad0274c53c5b3ef822.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", FORK_BLOCK);
        vm.label(GDC, "GDC");
        vm.label(PAIR, "GDC/WBNB Pair");
        vm.label(WBNB, "WBNB");
    }

    function _applyPatch() internal {
        vm.etch(GDC, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Same deployment as the PoC: the attacker EOA CREATEs GDCExploit at nonce 0.
    function _deployExploit() internal returns (GDCExploit exploit) {
        vm.deal(ATTACKER, 1 ether);
        vm.prank(ATTACKER);
        exploit = new GDCExploit();
    }

    /// Control: the unpatched token lets the attack drain the pair (same attack, same fork block).
    function test_vulnerable_pairDrained() public {
        GDCExploit exploit = _deployExploit();
        uint256 pairBefore = IERC20(WBNB).balanceOf(PAIR);
        uint256 attackerBefore = IERC20(WBNB).balanceOf(ATTACKER);

        vm.prank(ATTACKER);
        exploit.attack();

        uint256 drained = pairBefore - IERC20(WBNB).balanceOf(PAIR);
        uint256 profit = IERC20(WBNB).balanceOf(ATTACKER) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: pair WBNB drained", drained, 18);
        emit log_named_decimal_uint("vulnerable: attacker WBNB profit", profit, 18);
        assertGt(drained, 30 ether, "vulnerable pair should be drained");
        assertGt(profit, 30 ether, "vulnerable attack should profit");
    }

    /// Patched: the helper's seed buy from the pair is no longer an "LP removal", so GDC
    /// reverts BuyingProhibited, the pair's transfer fails and the whole attack reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        GDCExploit exploit = _deployExploit();
        uint256 pairWbnbBefore = IERC20(WBNB).balanceOf(PAIR);
        uint256 pairGdcBefore = IERC20(GDC).balanceOf(PAIR);
        uint256 attackerBefore = IERC20(WBNB).balanceOf(ATTACKER);

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("Pancake: TRANSFER_FAILED"));
        exploit.attack();

        emit log_named_decimal_uint("patched: pair WBNB after", IERC20(WBNB).balanceOf(PAIR), 18);
        emit log_named_decimal_uint("patched: pair GDC after", IERC20(GDC).balanceOf(PAIR), 18);
        assertEq(IERC20(WBNB).balanceOf(PAIR), pairWbnbBefore, "pair WBNB unchanged");
        assertEq(IERC20(GDC).balanceOf(PAIR), pairGdcBefore, "pair GDC unchanged");
        assertEq(IERC20(WBNB).balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
    }

    /// Patched: an honest depositor still gets its LP dust and can remove it (a real LP
    /// removal is still recognised), and can sell the GDC it received; a market buy is refused.
    function test_patched_depositorCanRemoveLiquidityAndSell_butNotBuy() public {
        _applyPatch();
        address user = makeAddr("honest depositor");
        vm.deal(user, 1 ether);

        // 1) Deposit 0.1 BNB from an EOA (the documented flow: plain BNB transfer to GDC).
        vm.prank(user, user);
        (bool ok,) = GDC.call{value: DEPOSIT_BNB}("");
        assertTrue(ok, "deposit");
        assertGt(IGDC(GDC).addLiquidityUnlockTime(user), 0, "deposit recorded");
        uint256 lp = IERC20(PAIR).balanceOf(user);
        assertGt(lp, 0, "depositor received LP dust");

        // 2) Remove that liquidity: the pair sends WBNB and GDC to the depositor.
        vm.startPrank(user, user);
        IERC20(PAIR).transfer(PAIR, lp);
        (uint256 wbnbOut, uint256 gdcOut) = IPancakePairLP(PAIR).burn(user);
        vm.stopPrank();
        emit log_named_decimal_uint("removed LP: WBNB out", wbnbOut, 18);
        emit log_named_decimal_uint("removed LP: GDC out", gdcOut, 18);
        assertGt(gdcOut, 0, "LP removal still allowed");
        assertEq(IERC20(GDC).balanceOf(user), gdcOut, "GDC from LP removal received");

        // 3) Sell that GDC into the pair: the sell tax runs and the user is paid in WBNB.
        uint256 wbnbBefore = IERC20(WBNB).balanceOf(user);
        vm.startPrank(user, user);
        IERC20(GDC).transfer(PAIR, gdcOut);
        (uint112 r0, uint112 r1,) = IPancakePair(PAIR).getReserves();
        uint256 amountIn = IERC20(GDC).balanceOf(PAIR) - uint256(r1);
        uint256 out = _getAmountOut(amountIn, r1, r0);
        IPancakePair(PAIR).swap(out, 0, user, "");
        vm.stopPrank();
        uint256 sold = IERC20(WBNB).balanceOf(user) - wbnbBefore;
        emit log_named_decimal_uint("sell: GDC credited to pair", amountIn, 18);
        emit log_named_decimal_uint("sell: WBNB received", sold, 18);
        assertGt(sold, 0, "sell pays WBNB");
        assertLt(amountIn, gdcOut, "sell tax still applied");

        // 4) A market buy by the same depositor is refused (BuyingProhibited inside the pair transfer).
        deal(WBNB, user, 1 ether);
        vm.startPrank(user, user);
        IERC20(WBNB).transfer(PAIR, 1 ether);
        (r0, r1,) = IPancakePair(PAIR).getReserves();
        out = _getAmountOut(1 ether, r0, r1);
        vm.expectRevert(bytes("Pancake: TRANSFER_FAILED"));
        IPancakePair(PAIR).swap(0, out, user, "");
        vm.stopPrank();
    }
}
