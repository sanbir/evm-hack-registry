// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import {Test} from "forge-std/Test.sol";
import {SKCAttacker, SKCControl, WBNB, SKC, PAIR} from "./SKC_exp.sol";

// Patch verification for the SKC ("Spark") removal drain (BNB Chain, 2026-12-18).
//
// The fix (patch/fix.diff): SKCToken._processPreviousRemoval may take SKC out of the pair at most
// once per block, and by at most 1% of the pair's SKC reserve (REMOVAL_CAP_BPS = 100), whatever
// maxRemovalBps was configured to (10000 on chain). The block of the last removal is kept in one
// new storage slot appended after the token's last variable.
//
// patch/runtime/<address>.hex is the patched source compiled with the on-chain token's exact
// settings (solc 0.8.24, via-IR, optimizer 200 runs, cancun; the original source reproduces the
// deployed bytecode), with the on-chain immutables carried over. crypto-training's
// scripts/build-poc-patch.mjs builds it, and it is the same code the EVM Playground runs in
// "Patched" mode. vm.etch replaces only the code, so the token's storage (balances, the pending
// removal gross, maxRemovalBps = 10000) is the fork's.
//
// Run offline: bash ../_shared/run-poc/run_poc.sh 2026-12-SKC_exp -vv

interface ISKCTokenView {
    function pendingRemovalGross() external view returns (uint256);
    function maxRemovalBps() external view returns (uint256);
}

contract SKC_patch is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x0aa30a33538b057c5129c2ed3f837e7774b72739.hex";
    ISKCTokenView constant TOKEN = ISKCTokenView(address(SKC));

    // Recorded by _runUntilAttack, to show the ordinary removal is the same on both versions.
    uint256 skcBeforeHelperSales;
    uint256 grossBeforeHelperSales;
    uint256 removedByFirstHelperSale;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 140_046_764);
        vm.label(address(WBNB), "WBNB");
        vm.label(address(SKC), "SKC");
        vm.label(address(PAIR), "SKC/WBNB pair");
    }

    function _applyPatch() internal {
        vm.etch(address(SKC), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    // The attacker's steps before the last transaction, exactly as in test/SKC_exp.sol:
    // block 140046765 prepare; block 140046775 the six helper sales and the six own-funds buys.
    function _runUntilAttack() internal returns (SKCAttacker exploiter) {
        vm.roll(140_046_765);
        vm.warp(1_797_588_613);
        exploiter = new SKCAttacker();
        vm.deal(address(exploiter), 200 ether);
        exploiter.prepare();
        (skcBeforeHelperSales,,) = PAIR.getReserves();
        grossBeforeHelperSales = TOKEN.pendingRemovalGross();

        vm.roll(140_046_775);
        vm.warp(1_797_588_618);
        exploiter.sellHelpers(0, 4);
        // The first helper sale settles the removal owed for the earlier, ordinary sales and
        // syncs the pair; the helpers' own SKC then sits in the pair unsynced.
        (uint256 skcAfterFirstHelperSale,,) = PAIR.getReserves();
        removedByFirstHelperSale = skcBeforeHelperSales - skcAfterFirstHelperSale;
        exploiter.sellHelpers(4, 6);
        exploiter.buyWithOwnFunds();
    }

    /// Control: on the original SKCToken the attack empties the pair's WBNB.
    function test_vulnerable_exploitDrainsPair() public {
        (, uint256 pairWbnbBefore,) = PAIR.getReserves();
        SKCAttacker exploiter = _runUntilAttack();
        exploiter.attack();

        (uint256 pairSkcAfter, uint256 pairWbnbAfter,) = PAIR.getReserves();
        uint256 wbnbAfter = WBNB.balanceOf(address(exploiter));
        emit log_named_decimal_uint("vulnerable: pair WBNB before", pairWbnbBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair WBNB after", pairWbnbAfter, 18);
        emit log_named_uint("vulnerable: pair SKC after (wei)", pairSkcAfter);
        emit log_named_decimal_int("vulnerable: attacker net WBNB", int256(wbnbAfter) - 200 ether, 18);
        emit log_named_decimal_uint("vulnerable: SKC removed by the first helper sale", removedByFirstHelperSale, 18);
        assertGt(wbnbAfter, 200 ether, "attacker should profit on the original code");
        assertLe(pairWbnbAfter, 1, "pair WBNB should be drained");
    }

    /// Control for the per-block limit: on the original SKCToken every sale settles a removal,
    /// so two sales in one block (with a pair.sync() between them) take SKC out of the pair twice.
    /// A cap that only limits one call could therefore be applied again and again in one block.
    function test_vulnerable_everySaleInABlockRemoves() public {
        SKCAttacker exploiter = _runUntilAttack();
        vm.roll(140_046_776);
        vm.warp(1_797_588_619);

        (uint256 skc0,,) = PAIR.getReserves();
        vm.prank(address(exploiter));
        SKC.transfer(address(PAIR), 1 ether);
        (uint256 skc1,,) = PAIR.getReserves();
        assertLt(skc1, skc0, "first sale of the block removed SKC from the pair");
        assertEq(TOKEN.pendingRemovalGross(), 1 ether, "all earlier gross was processed in one call");

        PAIR.sync();
        (uint256 skc2,,) = PAIR.getReserves();
        vm.prank(address(exploiter));
        SKC.transfer(address(PAIR), 1 ether);
        (uint256 skc3,,) = PAIR.getReserves(); // synced by the second removal
        emit log_named_decimal_uint("vulnerable: removed by the first sale of the block", skc0 - skc1, 18);
        emit log_named_decimal_uint("vulnerable: removed by the second sale of the same block", skc2 - skc3, 18);
        assertLt(skc3, skc2, "second sale of the same block removed SKC from the pair again");
    }

    /// Patched SKCToken: the same attack reverts, the pair keeps its WBNB and its SKC.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        assertEq(TOKEN.maxRemovalBps(), 10_000, "storage untouched: maxRemovalBps is still 10000");
        (, uint256 pairWbnbBefore,) = PAIR.getReserves();
        SKCAttacker exploiter = _runUntilAttack();

        (uint256 skcBeforeAttack, uint256 wbnbBeforeAttack,) = PAIR.getReserves();
        uint256 attackerWbnbBeforeAttack = WBNB.balanceOf(address(exploiter));
        uint256 grossBeforeAttack = TOKEN.pendingRemovalGross();

        // The trigger sale no longer empties the pair's SKC, so the swap for all of the pair's
        // WBNB fails PancakeSwap's K check for every buy size the exploit tries.
        vm.expectRevert(bytes("no buy size leaves SKC in the pair"));
        exploiter.attack();

        (uint256 skcAfter, uint256 wbnbAfter,) = PAIR.getReserves();
        uint256 attackerWbnb = WBNB.balanceOf(address(exploiter));
        emit log_named_decimal_uint("patched: pair WBNB at the fork block", pairWbnbBefore, 18);
        emit log_named_decimal_uint("patched: pair WBNB after the reverted attack", wbnbAfter, 18);
        emit log_named_decimal_uint("patched: pair SKC after the reverted attack", skcAfter, 18);
        emit log_named_decimal_uint("patched: pending removal gross (SKC)", grossBeforeAttack, 18);
        emit log_named_decimal_int("patched: attacker net WBNB", int256(attackerWbnb) - 200 ether, 18);
        emit log_named_decimal_uint("patched: pair SKC before the helper sales", skcBeforeHelperSales, 18);
        emit log_named_decimal_uint("patched: removal gross pending before the helper sales", grossBeforeHelperSales, 18);
        emit log_named_decimal_uint("patched: SKC removed by the first helper sale", removedByFirstHelperSale, 18);

        // The removal owed for the ordinary sales before the attack was settled in full: it is
        // far below the 1% cap, so the patch does not change it.
        assertGt(removedByFirstHelperSale, 0, "the first helper sale settled the ordinary removal");
        assertLt(removedByFirstHelperSale, skcBeforeHelperSales / 100, "which is under 1% of the reserve");
        assertEq(skcAfter, skcBeforeAttack, "pair SKC reserve untouched by the reverted attack");
        assertEq(wbnbAfter, wbnbBeforeAttack, "pair WBNB reserve untouched by the reverted attack");
        assertGt(wbnbAfter, pairWbnbBefore, "pair holds more WBNB than at the fork block, not 1 wei");
        assertEq(attackerWbnb, attackerWbnbBeforeAttack, "attack() moved no WBNB");
        assertLt(attackerWbnb, 200 ether, "attacker has less WBNB than it started with");
        assertEq(WBNB.balanceOf(address(PAIR)), wbnbAfter, "pair WBNB balance matches its reserve");
    }

    /// The fix at its own level: with ~2.58 billion SKC of removal gross pending, the next block's
    /// first sale removes at most 1% of the pair's SKC reserve, and a second sale in the same
    /// block removes nothing, even after pair.sync().
    function test_patched_removalIsOncePerBlockAndCapped() public {
        _applyPatch();
        SKCAttacker exploiter = _runUntilAttack();

        vm.roll(140_046_776);
        vm.warp(1_797_588_619);
        (uint256 skc0,,) = PAIR.getReserves();
        uint256 gross0 = TOKEN.pendingRemovalGross();

        // First sale of the block (1 SKC from the attack contract, which holds the bought SKC).
        vm.prank(address(exploiter));
        SKC.transfer(address(PAIR), 1 ether);
        (uint256 skc1,,) = PAIR.getReserves(); // synced by the removal, before the 1 SKC arrives
        uint256 gross1 = TOKEN.pendingRemovalGross();
        emit log_named_decimal_uint("pair SKC before the sale", skc0, 18);
        emit log_named_decimal_uint("pair SKC after the first sale's removal", skc1, 18);
        emit log_named_decimal_uint("removed by the first sale", skc0 - skc1, 18);
        assertLt(skc1, skc0, "the first sale of the block still settles a removal");
        assertLe(skc0 - skc1, skc0 / 100, "at most 1% of the reserve");
        assertGe(skc0 - skc1, skc0 / 100 - 2, "and the cap is what binds here (rounding aside)");
        assertLt(gross1, gross0, "the pending gross went down by what was processed");

        // Second sale in the same block, after a sync: no removal at all.
        PAIR.sync();
        (uint256 skc2,,) = PAIR.getReserves();
        vm.prank(address(exploiter));
        SKC.transfer(address(PAIR), 1 ether);
        PAIR.sync();
        (uint256 skc3,,) = PAIR.getReserves();
        emit log_named_decimal_uint("pair SKC after the second sale (same block)", skc3, 18);
        assertGe(skc3, skc2, "the second sale of the block removed nothing from the pair");
        assertEq(TOKEN.pendingRemovalGross(), gross1 + 1 ether, "pending gross only grew by the sale");

        // Next block: the removal resumes, again capped at 1%.
        vm.roll(140_046_777);
        vm.warp(1_797_588_620);
        vm.prank(address(exploiter));
        SKC.transfer(address(PAIR), 1 ether);
        (uint256 skc4,,) = PAIR.getReserves();
        assertLt(skc4, skc3, "the next block settles another slice");
        assertLe(skc3 - skc4, skc3 / 100, "again at most 1% of the reserve");
    }

    /// Honest trading still works on the patched token, and an ordinary pending removal is
    /// settled in full: the same buy-then-sell round trip as the PoC's negative control.
    function test_patched_honestRoundTripStillWorks() public {
        _applyPatch();
        vm.roll(140_046_765);
        vm.warp(1_797_588_613);
        SKCControl control = new SKCControl();
        vm.deal(address(control), 2 ether);
        control.buy();
        uint256 bought = SKC.balanceOf(address(control));
        assertGt(bought, 0, "the buy delivered SKC");

        vm.roll(140_046_775);
        vm.warp(1_797_588_618);
        (uint256 skcBefore,,) = PAIR.getReserves();
        uint256 grossBefore = TOKEN.pendingRemovalGross();
        uint256 wbnbEnd = control.sellBack();

        emit log_named_decimal_uint("honest: SKC bought with 2 WBNB", bought, 18);
        emit log_named_decimal_uint("honest: WBNB back from the sale", wbnbEnd, 18);
        emit log_named_decimal_uint("honest: pending removal gross before the sale", grossBefore, 18);
        assertEq(SKC.balanceOf(address(control)), 0, "all SKC sold");
        assertGt(wbnbEnd, 1 ether, "the sale paid out WBNB");
        assertLt(wbnbEnd, 2 ether, "minus the trade taxes and the swap fee");
        // The gross pending at the fork (about 2.49M SKC) is far below 1% of the reserve, so it is
        // processed in full and only this sale's own amount is left pending.
        assertGt(grossBefore, 0, "there was a removal pending");
        assertLt(grossBefore * 4000 / 10_000, skcBefore / 100, "its removal is under the 1% cap");
        assertEq(TOKEN.pendingRemovalGross(), bought, "previous gross settled, this sale now pending");
    }
}
