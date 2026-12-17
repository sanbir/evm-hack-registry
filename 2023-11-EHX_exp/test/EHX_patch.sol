// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "./2023-11-EHX.sol";

// Patch verification for the EHX (Eterna) exploit, Nov 2023.
//
// The fix (patch/fix.diff): Token._transfer() runs its automatic buyback (the token
// contract spending 0.001 of its own BNB on EHX, sent to 0xdead) at most once per block,
// via a new `lastBuyBackBlock` variable appended after the last state variable. The
// patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/Token.sol)
// compiled with the on-chain contract's exact compiler settings, immutables carried over;
// it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the
// EVM Playground runs in "Patched" mode.
//
// The attack is the exploit contract of test/2023-11-EHX.sol (the file the Playground
// replays), deployed and run unchanged against both versions.
//
// Run: _shared/run_poc.sh 2023-11-EHX_exp --match-path test/EHX_patch.sol -vv

interface IEHX {
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
    function buyBackAmount() external view returns (uint256);
}

contract EHXPatchTest is Test {
    address constant TOKEN = 0xe1747a23C44f445062078e3C528c9F4c28C50a51;
    address constant PAIR = 0x3407c5398256cc242a7a22c373D9F252BaB37458;
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;
    IERC20 constant WBNB_ = IERC20(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
    string constant PATCHED_RUNTIME = "patch/runtime/0xe1747a23c44f445062078e3c528c9f4c28c50a51.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 33_503_911);
        vm.label(TOKEN, "EHX");
        vm.label(PAIR, "EHX_WBNB");
    }

    function _applyPatch() internal {
        vm.etch(TOKEN, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original token the attack nets ~1.909 WBNB, paid for with the
    /// token contract's own BNB (one 0.001 BNB buyback per loop iteration).
    function test_vulnerable_buybackLoopDrainsTokenBnb() public {
        uint256 tokenBnbBefore = TOKEN.balance;
        EHXExploit exploit = new EHXExploit();
        exploit.testExploit();
        uint256 profit = WBNB_.balanceOf(address(exploit));
        emit log_named_decimal_uint("vulnerable: exploit WBNB profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: EHX contract BNB spent", tokenBnbBefore - TOKEN.balance, 18);
        assertGt(profit, 1.9 ether, "attack should profit on the original token");
        assertGe(tokenBnbBefore - TOKEN.balance, 1.9 ether, "token contract BNB spent on buybacks");
    }

    /// Patched: the same attack cannot even repay its flash loan; the token keeps its BNB.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 tokenBnbBefore = TOKEN.balance;
        uint256 pairWbnbBefore = WBNB_.balanceOf(PAIR);
        EHXExploit exploit = new EHXExploit();
        vm.expectRevert(bytes(""));
        exploit.testExploit();
        emit log_named_decimal_uint("patched: exploit WBNB", WBNB_.balanceOf(address(exploit)), 18);
        emit log_named_decimal_uint("patched: EHX contract BNB", TOKEN.balance, 18);
        assertEq(WBNB_.balanceOf(address(exploit)), 0, "no profit");
        assertEq(TOKEN.balance, tokenBnbBefore, "token contract BNB untouched");
        assertEq(WBNB_.balanceOf(PAIR), pairWbnbBefore, "pair WBNB untouched");
    }

    /// Patched: the attack loop run in isolation (no flash loan) now triggers one buyback, not 2,000.
    function test_patched_loopTriggersOneBuyback() public {
        _applyPatch();
        address holder = makeAddr("holder");
        deal(TOKEN, holder, 1_000_000 ether);
        uint256 tokenBnbBefore = TOKEN.balance;
        uint256 slice = IEHX(TOKEN).balanceOf(holder) / 300e6;
        vm.startPrank(holder);
        for (uint256 i; i < 50; ++i) {
            IEHX(TOKEN).transfer(PAIR, slice);
            Uni_Pair_V2(PAIR).skim(holder);
        }
        vm.stopPrank();
        emit log_named_decimal_uint("patched: EHX contract BNB spent by 50 loop iterations", tokenBnbBefore - TOKEN.balance, 18);
        assertEq(tokenBnbBefore - TOKEN.balance, IEHX(TOKEN).buyBackAmount(), "exactly one buyback");
    }

    /// Patched: honest transfers still pay the 25% fee and still drive the buyback, once per block.
    function test_patched_buybackStillRunsOncePerBlock() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        deal(TOKEN, alice, 1_000 ether);
        uint256 amount = 100 ether;

        uint256 bnb0 = TOKEN.balance;
        uint256 dead0 = IEHX(TOKEN).balanceOf(DEAD);
        vm.prank(alice);
        IEHX(TOKEN).transfer(bob, amount);
        assertEq(IEHX(TOKEN).balanceOf(bob), amount * 75 / 100, "recipient gets 75%");
        assertEq(bnb0 - TOKEN.balance, IEHX(TOKEN).buyBackAmount(), "first transfer buys back");
        uint256 dead1 = IEHX(TOKEN).balanceOf(DEAD);
        assertGt(dead1, dead0, "bought-back EHX sent to 0xdead");

        // Same block: no second buyback.
        uint256 bnb1 = TOKEN.balance;
        vm.prank(alice);
        IEHX(TOKEN).transfer(bob, amount);
        assertEq(TOKEN.balance, bnb1, "no second buyback in the same block");
        assertEq(IEHX(TOKEN).balanceOf(DEAD), dead1);

        // Next block: the buyback runs again.
        vm.roll(block.number + 1);
        vm.prank(alice);
        IEHX(TOKEN).transfer(bob, amount);
        assertEq(bnb1 - TOKEN.balance, IEHX(TOKEN).buyBackAmount(), "buyback runs again next block");
        assertGt(IEHX(TOKEN).balanceOf(DEAD), dead1);
        emit log_named_decimal_uint("patched: bob EHX after 3 transfers of 100", IEHX(TOKEN).balanceOf(bob), 18);
    }
}
