// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import {Exploit} from "./2026-12-XaveFinanceFXPool.sol";

// Patch verification for the Xave Finance FXPool targetSwap mispricing (Polygon, 2026-12-07).
//
// The FXPool 0x6156f030 delegatecalls the external library `Swaps` (0x3e244580) for its swaps.
// For an exact-out swap that pays with the quote currency (USDC -> tagPHP), Swaps.targetSwap()
// divides the target amount by the oracle rate, runs the curve on the number the assimilator
// hands back, and multiplies the curve's OUTPUT by the rate afterwards. That number is the token
// count, not its USD value, so the curve is evaluated on a pool that seems to hold 2,249,941 USD
// of tagPHP instead of 281,125, and the swap is paid a rebalancing rebate the real pool does not owe: buying
// 2,000,000 tagPHP costs 28,973.01 USDC while originSwap pays 31,157.70 USDC for the same tokens.
//
// The fix (patch/fix.diff, contracts/Swaps.sol): convert the amount to numeraire where it is read,
// before the balances and the curve math are built on it, and drop the rescale of the output. Both
// swap directions are then priced on the same curve and a round trip only pays the fee.
//
// patch/runtime/<library>.hex is the patched source compiled by patch/build-runtime.py with the
// library's own settings (solc 0.7.3, optimizer 200); the same script first checks that the
// unpatched source (patch/original/, from github.com/xave-finance/amm-v1) reproduces the deployed
// library byte for byte.
//
// Run offline: _shared/run_poc.sh 2026-12-XaveFinanceFXPool_exp --match-path test/XaveFinanceFXPool_patch.sol -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface IFXPoolLike {
    function originSwap(address origin, address target, uint256 originAmount, uint256 minTargetAmount, uint256 deadline)
        external
        returns (uint256 targetAmount);
    function targetSwap(address origin, address target, uint256 maxOriginAmount, uint256 targetAmount, uint256 deadline)
        external
        returns (uint256 originAmount);
    function viewOriginSwap(address origin, address target, uint256 originAmount) external view returns (uint256);
    function viewTargetSwap(address origin, address target, uint256 targetAmount) external view returns (uint256);
}

contract XaveFinanceFXPool_patch is Test {
    address constant USDC = 0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174;
    address constant PHP = 0x69a8Aaa4318f4803B3517F78a2ca6c859F5349f3; // tagPHP, 18 decimals
    address constant POOL = 0x6156f030B877344470BAC075a708d7E27602cc17; // FXPool HLP/tagPHP-USDC
    address constant SWAPS = 0x3E24458059C4A06d82c9dfc4880f00194718754C; // the pool's Swaps library
    address constant ATTACKER = 0x1111111111111111111111111111111111111111; // Exploit's profit receiver

    string constant PATCHED_RUNTIME = "patch/runtime/0x3e24458059c4a06d82c9dfc4880f00194718754c.hex";

    uint256 constant POOL_USDC = 54_151_521077; // 54,151.521077 USDC in the pool at the fork block
    uint256 constant POOL_PHP = 18_029_941_013898515459711245; // 18,029,941.01 tagPHP

    function setUp() public {
        // Same fork as the PoC: the parent block of the exploit transaction.
        vm.createSelectFork("http://127.0.0.1:8549", 98_643_267);
        vm.label(USDC, "USDC");
        vm.label(PHP, "tagPHP");
        vm.label(POOL, "FXPool(HLP/tagPHP-USDC)");
        vm.label(SWAPS, "Swaps");
        assertEq(IERC20Like(USDC).balanceOf(POOL), POOL_USDC, "pool USDC at the fork block");
        assertEq(IERC20Like(PHP).balanceOf(POOL), POOL_PHP, "pool tagPHP at the fork block");
    }

    function _applyPatch() internal {
        vm.etch(SWAPS, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    // The attacker's loop body without the flash loan: buy `n` tagPHP exact-out, sell it straight back.
    function _roundTrips(uint256 n, uint256 loops) internal returns (int256 net) {
        deal(USDC, address(this), 300_000e6);
        IERC20Like(USDC).approve(POOL, type(uint256).max);
        IERC20Like(PHP).approve(POOL, type(uint256).max);
        uint256 dl = block.timestamp + 1000;
        for (uint256 i = 0; i < loops; i++) {
            uint256 paid = IFXPoolLike(POOL).targetSwap(USDC, PHP, type(uint256).max, n, dl);
            uint256 got = IFXPoolLike(POOL).originSwap(PHP, USDC, n - 1, 0, dl);
            if (i == 0) {
                emit log_named_decimal_uint("  first trip: USDC paid for the tagPHP (targetSwap)", paid, 6);
                emit log_named_decimal_uint("  first trip: USDC received selling it back (originSwap)", got, 6);
            }
        }
        net = int256(IERC20Like(USDC).balanceOf(address(this))) - int256(uint256(300_000e6));
    }

    // Control: the original library. The flash-loaned round trips drain the pool's USDC.
    function test_vulnerable_roundTripDrainsPool() public {
        Exploit exploit = new Exploit();
        exploit.run();

        uint256 profit = IERC20Like(USDC).balanceOf(ATTACKER);
        emit log_named_decimal_uint("attacker USDC profit", profit, 6);
        emit log_named_decimal_uint("pool USDC after", IERC20Like(USDC).balanceOf(POOL), 6);
        assertEq(profit, 16_979_541156, "the attacker nets 16,979.541156 USDC");
        assertEq(IERC20Like(USDC).balanceOf(POOL), POOL_USDC - profit, "all of it comes out of the pool");
        assertEq(IERC20Like(PHP).balanceOf(POOL), POOL_PHP, "the pool's tagPHP is back where it started");
    }

    // The same attack against the patched library: the round trips now cost the fee, the flash
    // loan cannot be repaid, and the whole transaction reverts. The pool keeps every token.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        Exploit exploit = new Exploit();

        vm.expectRevert(bytes("ERC20: transfer amount exceeds balance"));
        exploit.run();

        assertEq(IERC20Like(USDC).balanceOf(ATTACKER), 0, "the attacker gets nothing");
        assertEq(IERC20Like(USDC).balanceOf(address(exploit)), 0, "nothing is left in the attack contract");
        assertEq(IERC20Like(USDC).balanceOf(POOL), POOL_USDC, "the pool keeps its 54,151.521077 USDC");
        assertEq(IERC20Like(PHP).balanceOf(POOL), POOL_PHP, "the pool keeps its tagPHP");
    }

    // The root cause, not only this transaction: with the attacker's own capital (no loan to
    // repay, so nothing reverts) the 20 round trips of 2,000,000 tagPHP lose money on the patched
    // library, and the pool ends up with more USDC than it started with.
    function test_patched_roundTripOnlyPaysTheFee() public {
        uint256 snap = vm.snapshotState();
        emit log_string("original library, 20 round trips of 2,000,000 tagPHP:");
        int256 netVulnerable = _roundTrips(2_000_000e18, 20);
        emit log_named_decimal_int("  net USDC", netVulnerable, 6);
        assertEq(netVulnerable, int256(16_979_541156), "original: the same 16,979.541156 USDC gain");
        vm.revertToState(snap);

        _applyPatch();
        emit log_string("patched library, the same 20 round trips:");
        int256 netPatched = _roundTrips(2_000_000e18, 20);
        emit log_named_decimal_int("  net USDC", netPatched, 6);
        emit log_named_decimal_uint("  pool USDC after", IERC20Like(USDC).balanceOf(POOL), 6);
        assertLt(netPatched, 0, "patched: a round trip cannot profit");
        assertGt(netPatched, -5e6, "patched: it only costs the two swap fees (about 0.06 USDC a trip)");
        assertEq(IERC20Like(USDC).balanceOf(POOL), POOL_USDC + uint256(-netPatched), "the pool gains what the trader loses");
        assertGe(IERC20Like(PHP).balanceOf(POOL), POOL_PHP, "and loses no tagPHP");
    }

    // An honest exact-out buy: `user` buys exactly `n` tagPHP with USDC.
    function _buyExactOut(address user, uint256 n) internal returns (uint256 paid) {
        deal(USDC, user, 10_000e6);
        vm.startPrank(user);
        IERC20Like(USDC).approve(POOL, type(uint256).max);
        paid = IFXPoolLike(POOL).targetSwap(USDC, PHP, type(uint256).max, n, block.timestamp + 1000);
        vm.stopPrank();
    }

    // An honest exact-out buy still works, and is now priced on the same curve as originSwap.
    function test_patched_exactOutBuyMatchesOriginSwapCurve() public {
        uint256 n = 100_000e18; // buy 100,000 tagPHP
        address user = makeAddr("honest buyer");

        // Original library: targetSwap takes less USDC than originSwap needs for the same tokens.
        uint256 snap = vm.snapshotState();
        uint256 paidVuln = _buyExactOut(user, n);
        vm.revertToState(snap);
        uint256 backVuln = IFXPoolLike(POOL).viewOriginSwap(USDC, PHP, paidVuln);
        emit log_named_decimal_uint("original: USDC charged for 100,000 tagPHP", paidVuln, 6);
        emit log_named_decimal_uint("original: tagPHP that originSwap gives for that USDC", backVuln, 18);
        assertLt(backVuln, (n * 99) / 100, "original: the two directions disagree by more than 1%");

        _applyPatch();
        uint256 quote = IFXPoolLike(POOL).viewTargetSwap(USDC, PHP, n);
        uint256 back = IFXPoolLike(POOL).viewOriginSwap(USDC, PHP, quote);
        uint256 paid = _buyExactOut(user, n);
        emit log_named_decimal_uint("patched:  USDC charged for 100,000 tagPHP", paid, 6);
        emit log_named_decimal_uint("patched:  tagPHP that originSwap gives for that USDC", back, 18);
        emit log_named_decimal_uint("patched:  tagPHP received", IERC20Like(PHP).balanceOf(user), 18);

        // Same curve: what is left between the two directions is the 0.0001% fee and rounding.
        assertApproxEqRel(back, n, 0.00001e18, "patched: targetSwap and originSwap agree to 0.001%");
        assertLe(back, n, "patched: and the exact-out side is never the cheaper one");
        assertEq(paid, quote, "the swap charges exactly what viewTargetSwap quoted");
        assertEq(IERC20Like(USDC).balanceOf(user), 10_000e6 - paid, "the buyer paid that much USDC");
        assertApproxEqAbs(IERC20Like(PHP).balanceOf(user), n, 1, "and received the 100,000 tagPHP (1 wei of rounding)");
        assertEq(IERC20Like(USDC).balanceOf(POOL), POOL_USDC + paid, "the pool received the USDC");
        assertEq(IERC20Like(PHP).balanceOf(POOL), POOL_PHP - IERC20Like(PHP).balanceOf(user), "and paid out the tagPHP");
    }

    // The swap paths the fix does not touch give the same amounts, to the wei, before and after.
    function _otherSwaps() internal returns (uint256 phpBought, uint256 usdcBack, uint256 phpPaid) {
        address user = makeAddr("honest trader");
        deal(USDC, user, 10_000e6);
        vm.startPrank(user);
        IERC20Like(USDC).approve(POOL, type(uint256).max);
        IERC20Like(PHP).approve(POOL, type(uint256).max);
        uint256 dl = block.timestamp + 1000;
        phpBought = IFXPoolLike(POOL).originSwap(USDC, PHP, 5_000e6, 0, dl); // exact in, USDC -> tagPHP
        usdcBack = IFXPoolLike(POOL).originSwap(PHP, USDC, phpBought / 2, 0, dl); // exact in, tagPHP -> USDC
        phpPaid = IFXPoolLike(POOL).targetSwap(PHP, USDC, type(uint256).max, 1_000e6, dl); // exact out, tagPHP -> USDC
        vm.stopPrank();
    }

    function test_patched_otherSwapPathsUnchanged() public {
        uint256 snap = vm.snapshotState();
        (uint256 a0, uint256 b0, uint256 c0) = _otherSwaps();
        vm.revertToState(snap);

        _applyPatch();
        (uint256 a1, uint256 b1, uint256 c1) = _otherSwaps();
        emit log_named_decimal_uint("originSwap 5,000 USDC -> tagPHP", a1, 18);
        emit log_named_decimal_uint("originSwap half of it -> USDC", b1, 6);
        emit log_named_decimal_uint("targetSwap tagPHP -> exactly 1,000 USDC, tagPHP paid", c1, 18);
        assertGt(a1, 0);
        assertEq(a1, a0, "originSwap USDC -> tagPHP unchanged");
        assertEq(b1, b0, "originSwap tagPHP -> USDC unchanged");
        assertEq(c1, c0, "targetSwap tagPHP -> USDC (base origin) unchanged");
    }
}
