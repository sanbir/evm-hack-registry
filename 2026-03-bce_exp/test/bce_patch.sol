// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./bce_exp.sol"; // BCEExploit + PairFlashHelper (the PoC's attack) and the address constants

// Patch verification for the BCE / PancakeSwap BCE-USDT pool drain, BSC, March 2026.
//
// The fix (patch/fix.diff): a sell no longer books a deferred burn against the pair. The
// destruction share of a sell, (value * per * 10) / 100, is burned from the SELLER's own
// tokens at the moment of the sell, and the ordinary-transfer branch no longer burns
// `scheduledDestruction` out of the pair and sync()s it. Before the fix any later ordinary
// transfer burned the accumulated amount straight out of the LP's balance, so an attacker
// who first pulled the pair's BCE down to `scheduledDestruction` + dust could collapse the
// BCE reserve to 10,000 wei and sell into it for nearly all the USDT.
//
// patch/runtime/<bce>.hex is the patched source (patch/src/src/BCE.sol) compiled by
// patch/build-runtime.py with the on-chain settings (solc 0.8.33, optimizer 200 runs, prague),
// after it checks that the verified source reproduces the deployed runtime.
//
// Run offline: _shared/run_poc.sh 2026-03-bce_exp --match-path test/bce_patch.sol -vv

interface IBCEView is IERC20 {
    function scheduledDestruction() external view returns (uint256);
    function lanuchTime() external view returns (uint40);
}

contract BcePatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xcdb189d377ac1cf9d7b1d1a988f2025b99999999.hex";

    IBCEView constant bce = IBCEView(BCE);
    IERC20 constant usdt = IERC20(USDT_TOKEN);
    IPancakePair constant pair = IPancakePair(BCE_USDT_PAIR);
    IPancakeRouter constant router = IPancakeRouter(payable(PANCAKE_ROUTER));

    address[5] PLACEHOLDERS = [
        0x5615dEB798BB3E4dFa0139dFa1b3D433Cc23b72f, // this test contract's first CREATE (BCEExploit)
        0xb68419184079c7A69A9A7dECB53B691b30d5EB54, // the attack contract's PairFlashHelper
        ATTACKER,
        BNB_PAYMENT_RECEIVER,
        0x1579ca96EBd49A0B173f86C372436ab1AD393380
    ];

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 88_215_292);
        // anvil_state.json stores a one-byte code "0x00" on these empty accounts (the Playground
        // bundle has them empty). Two of them are CREATE targets of the attack (this test
        // contract's first CREATE and the attack contract's PairFlashHelper), so the original
        // testExploit() fails offline with CreateCollision; clearing them restores the fork-block state.
        for (uint256 i; i < PLACEHOLDERS.length; i++) vm.etch(PLACEHOLDERS[i], "");
        vm.label(BCE, "BCE");
        vm.label(BCE_USDT_PAIR, "BCE/USDT Pair");
        vm.label(USDT_TOKEN, "USDT");
        vm.label(ATTACK_CONTRACT, "Attack Contract");
    }

    function _applyPatch() internal {
        vm.etch(BCE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The attack exactly as test/bce_exp.sol runs it: BCEExploit's code at the historical
    /// attack contract, execute() called by the attacker EOA.
    function _runAttack() internal {
        BCEExploit replacement = new BCEExploit();
        vm.etch(ATTACK_CONTRACT, address(replacement).code);
        vm.prank(ATTACKER);
        IBCEExploit(ATTACK_CONTRACT).execute();
    }

    /// Control: on the original BCE the attack drains the pair's USDT.
    function test_vulnerable_pairDrained() public {
        uint256 pairUsdtBefore = usdt.balanceOf(BCE_USDT_PAIR);
        uint256 attackerBefore = usdt.balanceOf(ATTACKER);
        _runAttack();
        uint256 profit = usdt.balanceOf(ATTACKER) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: pair USDT before", pairUsdtBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT after", usdt.balanceOf(BCE_USDT_PAIR), 18);
        emit log_named_decimal_uint("vulnerable: attacker USDT profit", profit, 18);
        assertGt(profit, 600_000 ether, "attacker profits");
        assertLt(usdt.balanceOf(BCE_USDT_PAIR), pairUsdtBefore / 1_000_000, "pair drained");
    }

    /// The same attack against the patched BCE: the sell books no pair burn, so the second
    /// flash swap would have to leave the pair with 10,000 wei of BCE and its repayment is far
    /// more USDT than the attacker holds; the whole transaction reverts and the pair keeps
    /// its USDT.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairUsdtBefore = usdt.balanceOf(BCE_USDT_PAIR);
        uint256 pairBceBefore = bce.balanceOf(BCE_USDT_PAIR);
        (uint112 reserveUsdtBefore, uint112 reserveBceBefore,) = pair.getReserves();
        uint256 attackerBefore = usdt.balanceOf(ATTACKER);

        vm.expectRevert(bytes("BEP20: transfer amount exceeds balance"));
        this.runAttackExternal();

        (uint112 reserveUsdtAfter, uint112 reserveBceAfter,) = pair.getReserves();
        emit log_named_decimal_uint("patched: pair USDT", usdt.balanceOf(BCE_USDT_PAIR), 18);
        emit log_named_decimal_uint("patched: pair BCE", bce.balanceOf(BCE_USDT_PAIR), 18);
        emit log_named_decimal_uint("patched: attacker USDT profit", usdt.balanceOf(ATTACKER) - attackerBefore, 18);
        assertEq(usdt.balanceOf(BCE_USDT_PAIR), pairUsdtBefore, "pair keeps its USDT");
        assertEq(bce.balanceOf(BCE_USDT_PAIR), pairBceBefore, "pair keeps its BCE");
        assertEq(reserveUsdtAfter, reserveUsdtBefore, "USDT reserve unchanged");
        assertEq(reserveBceAfter, reserveBceBefore, "BCE reserve unchanged");
        assertEq(usdt.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
    }

    function runAttackExternal() external {
        _runAttack();
    }

    // ---- honest flow: buy, sell, then an ordinary transfer --------------------------------

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    /// The fork block is inside BCE's first 30 minutes after launch, when buys are limited to
    /// node holders; move past that window (same day, so no daily pool burn is due).
    function _afterLaunchWindow() internal {
        uint256 open = uint256(bce.lanuchTime()) + 30 minutes;
        if (block.timestamp < open) vm.warp(open);
        assertEq(block.timestamp / 1 days, uint256(1_774_245_553) / 1 days, "still the fork block's day");
    }

    function _buy(uint256 usdtIn) internal returns (uint256 bought) {
        deal(USDT_TOKEN, alice, usdtIn);
        address[] memory path = new address[](2);
        path[0] = USDT_TOKEN;
        path[1] = BCE;
        vm.startPrank(alice);
        usdt.approve(PANCAKE_ROUTER, type(uint256).max);
        router.swapExactTokensForTokensSupportingFeeOnTransferTokens(usdtIn, 0, path, alice, block.timestamp);
        vm.stopPrank();
        bought = bce.balanceOf(alice);
    }

    function _sell(uint256 bceIn) internal returns (uint256 usdtOut) {
        address[] memory path = new address[](2);
        path[0] = BCE;
        path[1] = USDT_TOKEN;
        uint256 before = usdt.balanceOf(alice);
        vm.startPrank(alice);
        bce.approve(PANCAKE_ROUTER, type(uint256).max);
        router.swapExactTokensForTokensSupportingFeeOnTransferTokens(bceIn, 0, path, alice, block.timestamp);
        vm.stopPrank();
        usdtOut = usdt.balanceOf(alice) - before;
    }

    /// Patched: an honest user buys, sells (past the 1-minute cooldown) and transfers. The
    /// sell's destruction share is burned from the seller, nothing is scheduled against the
    /// pair, and the later ordinary transfer leaves the pair's reserves untouched.
    function test_patched_buySellTransferWork() public {
        _applyPatch();
        _afterLaunchWindow();
        uint256 bought = _buy(1_000 ether);
        assertGt(bought, 0, "alice bought BCE");
        vm.warp(block.timestamp + 61);

        uint256 sellAmount = bought / 2;
        (, uint112 reserveBceBeforeSell,) = pair.getReserves();
        vm.recordLogs();
        uint256 usdtOut = _sell(sellAmount);
        uint256 burnedFromSeller = _burnedFrom(alice, vm.getRecordedLogs());
        (uint112 reserveUsdtAfterSell, uint112 reserveBceAfterSell,) = pair.getReserves();

        // Expected split of the sell, from the source: 30% fee, then per*10% of the rest burned.
        uint256 fee = (sellAmount * 30) / 100;
        uint256 per = uint256(reserveBceBeforeSell) / 2_100_000 ether;
        if (per > 10) per = 10;
        uint256 destruction = ((sellAmount - fee) * per * 10) / 100;
        uint256 toPair = sellAmount - fee - destruction;

        emit log_named_decimal_uint("patched: BCE bought for 1,000 USDT", bought, 18);
        emit log_named_decimal_uint("patched: BCE sold", sellAmount, 18);
        emit log_named_uint("patched: per (destruction = per*10% of the post-fee amount)", per);
        emit log_named_decimal_uint("patched: burned from the seller", destruction, 18);
        emit log_named_decimal_uint("patched: USDT received", usdtOut, 18);

        assertGt(usdtOut, 0, "the sell pays USDT");
        assertEq(uint256(reserveBceAfterSell) - reserveBceBeforeSell, toPair, "pair receives value - fee - destruction");
        assertEq(burnedFromSeller, destruction, "the destruction share is burned from the seller at the sell");
        assertEq(bce.scheduledDestruction(), 0, "nothing scheduled against the pair");

        // An ordinary transfer afterwards: the pair's reserves do not move, bob gets half (transfer tax).
        vm.prank(alice);
        bce.transfer(bob, 10 ether);
        (uint112 reserveUsdtEnd, uint112 reserveBceEnd,) = pair.getReserves();
        assertEq(reserveBceEnd, reserveBceAfterSell, "no burn out of the pair");
        assertEq(reserveUsdtEnd, reserveUsdtAfterSell);
        assertEq(bce.balanceOf(bob), 5 ether, "bob receives the amount after the 50% transfer burn");
    }

    /// Sum of BCE Transfer(from -> address(0)) events in `logs`.
    function _burnedFrom(address from, Vm.Log[] memory logs) internal pure returns (uint256 sum) {
        bytes32 transferSig = keccak256("Transfer(address,address,uint256)");
        for (uint256 i; i < logs.length; i++) {
            Vm.Log memory l = logs[i];
            if (l.emitter == BCE && l.topics.length == 3 && l.topics[0] == transferSig
                && l.topics[1] == bytes32(uint256(uint160(from))) && l.topics[2] == bytes32(0)) {
                sum += abi.decode(l.data, (uint256));
            }
        }
    }

    /// Control: the same honest sell on the original code schedules a burn, and the next
    /// ordinary transfer by anyone takes it out of the pair's reserve.
    function test_vulnerable_sellSchedulesPairBurn() public {
        _afterLaunchWindow();
        uint256 bought = _buy(1_000 ether);
        vm.warp(block.timestamp + 61);
        uint256 scheduledBefore = bce.scheduledDestruction();
        _sell(bought / 2);
        uint256 scheduled = bce.scheduledDestruction();
        (, uint112 reserveBceAfterSell,) = pair.getReserves();

        vm.prank(alice);
        bce.transfer(bob, 10 ether);
        (, uint112 reserveBceEnd,) = pair.getReserves();
        emit log_named_decimal_uint("vulnerable: scheduledDestruction after the sell", scheduled, 18);
        emit log_named_decimal_uint("vulnerable: pair BCE reserve burned by the transfer", reserveBceAfterSell - reserveBceEnd, 18);
        assertGt(scheduled, scheduledBefore, "the sell schedules a burn");
        assertEq(uint256(reserveBceAfterSell) - reserveBceEnd, scheduled, "the transfer burns it out of the pair");
        assertEq(bce.scheduledDestruction(), 0);
    }
}
