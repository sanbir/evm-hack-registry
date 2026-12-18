// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "./JHY_exp.sol";

// Patch verification for the JHY token (BSC, Dec 2024) dividend over-credit.
//
// The fix (patch/fix.diff): on every taxed transfer into the pair, JHYToken._transfer
// now credits the dividend tracker with amount.mul(sellLP).div(100) - the 1% it has
// just transferred to the tracker - instead of amount.mul(sellLP), which was 100x that.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/JHYToken.sol) compiled with the on-chain contract's exact compiler settings;
// it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the
// EVM Playground runs in "Patched" mode.
//
// The attack is the PoC's own AttackContract1 (test/JHY_exp.sol). It is deployed with
// CREATE2 because the fork state already has code at this test contract's first CREATE
// address (the original testExploit() fails with CreateCollision for that reason).
//
// Run offline: _shared/run_poc.sh 2024-12-JHY_exp --match-path test/JHY_patch.sol -vv

interface IJhyDividend {
    function distributeCAKEDividends(uint256 amount) external;
}

contract JhyPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x30bea8ce5cd1ba592eb13fccd8973945dc8555c5.hex";
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 44857311 - 1);
        vm.label(JHY_ADDR, "JHYToken");
        vm.label(DIVIDEND_JHYLP, "DIVIDEND_JHYLP");
        vm.label(PANCAKE_LP, "JHY/USDT pair");
        vm.label(PANCAKE_V3_POOL, "V3 flash pool");
    }

    function _applyPatch() internal {
        vm.etch(JHY_ADDR, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _deployAttack() internal returns (AttackContract1 a) {
        a = new AttackContract1{salt: bytes32(uint256(0x4a4859))}();
    }

    /// Control: on the original JHYToken the same attack ends with ~11.2k USDT of profit.
    function test_vulnerable_exploitProfits() public {
        uint256 usdtBefore = IERC20(BSC_USD).balanceOf(address(this));
        uint256 trackerJhyBefore = IERC20(JHY_ADDR).balanceOf(DIVIDEND_JHYLP);
        AttackContract1 a = _deployAttack();
        a.attack();
        uint256 profit = IERC20(BSC_USD).balanceOf(address(this)) - usdtBefore;
        emit log_named_decimal_uint("vulnerable: attacker USDT profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: tracker JHY before", trackerJhyBefore, 18);
        emit log_named_decimal_uint("vulnerable: tracker JHY after", IERC20(JHY_ADDR).balanceOf(DIVIDEND_JHYLP), 18);
        assertGt(profit, 11_000 ether, "vulnerable JHY should pay out the over-credited dividends");
    }

    /// The patched token: the same attack no longer gets the conjured dividends, ends short
    /// of the 25,012.5 USDT it owes the flash pool, and the whole transaction reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 usdtBefore = IERC20(BSC_USD).balanceOf(address(this));
        uint256 trackerJhyBefore = IERC20(JHY_ADDR).balanceOf(DIVIDEND_JHYLP);
        uint256 pairUsdtBefore = IERC20(BSC_USD).balanceOf(PANCAKE_LP);
        uint256 flashUsdtBefore = IERC20(BSC_USD).balanceOf(PANCAKE_V3_POOL);

        AttackContract1 a = _deployAttack();
        vm.expectRevert(bytes("BEP20: transfer amount exceeds balance"));
        a.attack();

        assertEq(IERC20(BSC_USD).balanceOf(address(this)), usdtBefore, "attacker gains no USDT");
        assertEq(IERC20(JHY_ADDR).balanceOf(DIVIDEND_JHYLP), trackerJhyBefore, "tracker keeps its JHY");
        assertEq(IERC20(BSC_USD).balanceOf(PANCAKE_LP), pairUsdtBefore, "pool keeps its USDT");
        assertEq(IERC20(BSC_USD).balanceOf(PANCAKE_V3_POOL), flashUsdtBefore, "flash pool untouched");
    }

    /// The patched token still trades: an honest buy and sell go through, the sell still
    /// burns 2% and escrows 1% for LP dividends, and the tracker is credited exactly that 1%.
    function test_patched_sellCreditsOnePercentDividend() public {
        _applyPatch();
        address alice = makeAddr("alice");
        deal(BSC_USD, alice, 1_000 ether);

        address[] memory buyPath = new address[](2);
        buyPath[0] = BSC_USD;
        buyPath[1] = JHY_ADDR;
        address[] memory sellPath = new address[](2);
        sellPath[0] = JHY_ADDR;
        sellPath[1] = BSC_USD;

        vm.startPrank(alice);
        IERC20(BSC_USD).approve(PANCAKE_ROUTER, type(uint256).max);
        IERC20(JHY_ADDR).approve(PANCAKE_ROUTER, type(uint256).max);
        IPancakeRouter(payable(PANCAKE_ROUTER)).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            1_000 ether, 0, buyPath, alice, block.timestamp
        );
        uint256 jhy = IERC20(JHY_ADDR).balanceOf(alice);
        assertGt(jhy, 0, "buy delivers JHY");
        emit log_named_decimal_uint("patched: alice bought JHY", jhy, 18);

        uint256 deadBefore = IERC20(JHY_ADDR).balanceOf(DEAD);
        vm.expectCall(DIVIDEND_JHYLP, abi.encodeCall(IJhyDividend.distributeCAKEDividends, (jhy / 100)));
        IPancakeRouter(payable(PANCAKE_ROUTER)).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            jhy, 0, sellPath, alice, block.timestamp
        );
        vm.stopPrank();

        // The three fee legs are floored separately, so at most 1 wei of JHY can stay behind.
        assertLe(IERC20(JHY_ADDR).balanceOf(alice), 1, "all JHY sold");
        assertEq(IERC20(JHY_ADDR).balanceOf(DEAD) - deadBefore, jhy * 2 / 100, "2% burned to dead");
        uint256 usdtBack = IERC20(BSC_USD).balanceOf(alice);
        emit log_named_decimal_uint("patched: alice USDT after round trip", usdtBack, 18);
        emit log_named_decimal_uint("patched: dividend credited (1% of the sell)", jhy / 100, 18);
        assertGt(usdtBack, 900 ether, "sell returns USDT (minus fees and price impact)");
    }
}
