// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {HCTDrain} from "./2023-09-HCT.sol";

// Patch verification for the HCT (CoinToken, Sep 2023) reflection-token burn drain.
//
// The fix (patch/fix.diff): CoinToken._burn() converts the burned amount to reflection
// units at the current rate and takes it off both the burner's _rOwned and _rTotal (and
// _value off _tTotal, plus _tOwned for an excluded burner), so a burn no longer moves
// currentRate = _rTotal / _tTotal. The patched runtime in patch/runtime/<address>.hex is
// the patched source (patch/src/CoinToken.sol) compiled with the on-chain contract's exact
// compiler settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the
// same code the EVM Playground runs in "Patched" mode.
//
// The attack is HCTDrain from test/2023-09-HCT.sol: the DeFiHackLabs attack of
// test/HCT_exp.sol (testExploit + DPPFlashLoanCall) as a standalone contract, the same
// contract the Playground deploys. Profit stays in that contract.
//
// Run offline: _shared/run_poc.sh 2023-09-HCT_exp --match-path test/HCT_patch.sol -vv

interface IERC20Min {
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
}

interface IHCT is IERC20Min {
    function burn(uint256 _value) external;
}

interface IRouter {
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

interface IPair {
    function getReserves() external view returns (uint112, uint112, uint32);
}

IHCT constant HCT = IHCT(0x0FDfcfc398Ccc90124a0a41d920d6e2d0bD8CcF5);
IERC20Min constant WBNB = IERC20Min(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
IRouter constant ROUTER = IRouter(0x10ED43C718714eb63d5aA57B78B54704E256024E);
IPair constant PAIR = IPair(0xdbE783014Cb0662c629439FBBBa47e84f1B6F2eD);
address constant DODO = 0xFeAFe253802b77456B4627F8c2306a9CeBb5d681;

contract HCTPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x0fdfcfc398ccc90124a0a41d920d6e2d0bd8ccf5.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 31_528_198 - 1);
        vm.label(address(HCT), "HCT");
        vm.label(address(PAIR), "HCT/WBNB pair");
        vm.label(DODO, "DODO DPPOracle");
    }

    function _applyPatch() internal {
        vm.etch(address(HCT), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _reserves() internal view returns (uint256 rHct, uint256 rWbnb) {
        (uint112 r0, uint112 r1,) = PAIR.getReserves(); // token0 = HCT, token1 = WBNB
        return (r0, r1);
    }

    /// Control: on the original token the burn loop collapses the pair's HCT balance and the
    /// attacker keeps ~31.05 WBNB.
    function test_vulnerable_burnLoopDrainsPair() public {
        (, uint256 wbnbBefore) = _reserves();
        HCTDrain attacker = new HCTDrain();
        attacker.run();
        (uint256 hctAfter, uint256 wbnbAfter) = _reserves();
        emit log_named_decimal_uint("vulnerable: attacker WBNB profit", WBNB.balanceOf(address(attacker)), 18);
        emit log_named_decimal_uint("vulnerable: pair WBNB reserve before", wbnbBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair WBNB reserve after", wbnbAfter, 18);
        emit log_named_uint("vulnerable: pair HCT reserve after (wei)", hctAfter);
        assertGt(WBNB.balanceOf(address(attacker)), 31 ether, "vulnerable pair should be drained");
    }

    /// The same attack against the patched token: burning only shrinks the attacker's own
    /// balance, the pair's HCT balance never moves, the final sell of a few wei of HCT returns
    /// 0 WBNB and the pair rejects the zero-output swap, which reverts the whole flash loan.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (uint256 hctBefore, uint256 wbnbBefore) = _reserves();
        uint256 pairWbnbBal = WBNB.balanceOf(address(PAIR));
        uint256 pairHctBal = HCT.balanceOf(address(PAIR));
        uint256 dodoWbnb = WBNB.balanceOf(DODO);
        uint256 supply = HCT.totalSupply();

        HCTDrain attacker = new HCTDrain();
        vm.expectRevert(bytes("Pancake: INSUFFICIENT_OUTPUT_AMOUNT"));
        attacker.run();

        (uint256 hctAfter, uint256 wbnbAfter) = _reserves();
        emit log_named_decimal_uint("patched: attacker WBNB", WBNB.balanceOf(address(attacker)), 18);
        emit log_named_decimal_uint("patched: pair WBNB reserve after", wbnbAfter, 18);
        emit log_named_decimal_uint("patched: pair HCT reserve after", hctAfter, 18);
        assertEq(WBNB.balanceOf(address(attacker)), 0, "attacker gains nothing");
        assertEq(wbnbAfter, wbnbBefore, "WBNB reserve untouched");
        assertEq(hctAfter, hctBefore, "HCT reserve untouched");
        assertEq(WBNB.balanceOf(address(PAIR)), pairWbnbBal, "pair WBNB balance untouched");
        assertEq(HCT.balanceOf(address(PAIR)), pairHctBal, "pair HCT balance untouched");
        assertEq(WBNB.balanceOf(DODO), dodoWbnb, "DODO pool untouched");
        assertEq(HCT.totalSupply(), supply, "nothing burned");
    }

    /// The attack's key step in isolation: buy with the same 2,200 WBNB, then run the
    /// attacker's burn loop. The burner's balance falls to dust, total supply drops by exactly
    /// what was burned, and the pair's balanceOf stays exactly where it was, so a sync() has
    /// nothing to commit.
    function test_patched_burnDoesNotMovePairBalance() public {
        _applyPatch();
        address eve = makeAddr("eve");
        _buy(eve, 2_200 ether);
        uint256 pairBal = HCT.balanceOf(address(PAIR));
        uint256 bought = HCT.balanceOf(eve);
        uint256 supply = HCT.totalSupply();
        assertGt(bought, pairBal, "eve holds more HCT than the pair, as in the attack");

        uint256 burned;
        uint256 burns;
        vm.startPrank(eve);
        while (true) {
            uint256 bal = HCT.balanceOf(eve);
            if (bal <= 70) break;
            uint256 amt = bal * 8 / 10 - 1;
            HCT.burn(amt);
            burned += amt;
            ++burns;
            assertEq(HCT.balanceOf(address(PAIR)), pairBal, "pair balanceOf unchanged by every burn");
        }
        vm.stopPrank();

        assertEq(HCT.totalSupply(), supply - burned, "supply drops by exactly the burned amount");
        assertLe(HCT.balanceOf(eve), 70, "burner is left with dust");
        emit log_named_uint("burn calls", burns);
        emit log_named_uint("burner HCT left (wei)", HCT.balanceOf(eve));
        emit log_named_decimal_uint("pair HCT balanceOf before and after", pairBal, 18);
    }

    /// Honest use still works on the patched token: buy, burn part, transfer, sell back.
    function test_patched_buyBurnTransferSellStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        _buy(alice, 10 ether);
        uint256 got = HCT.balanceOf(alice);
        uint256 supply = HCT.totalSupply();
        assertGt(got, 0, "alice received HCT");

        uint256 burnAmt = got / 4;
        vm.prank(alice);
        HCT.burn(burnAmt);
        assertEq(HCT.totalSupply(), supply - burnAmt, "supply drops by the burned amount");
        assertApproxEqAbs(HCT.balanceOf(alice), got - burnAmt, 1, "alice's balance drops by the burned amount");

        vm.prank(alice);
        HCT.transfer(bob, got / 4);
        assertGt(HCT.balanceOf(bob), 0, "bob received HCT");

        uint256 left = HCT.balanceOf(alice);
        vm.startPrank(alice);
        HCT.approve(address(ROUTER), type(uint256).max);
        address[] memory path = new address[](2);
        path[0] = address(HCT);
        path[1] = address(WBNB);
        ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(left, 0, path, alice, block.timestamp);
        vm.stopPrank();
        assertGt(WBNB.balanceOf(alice), 0, "alice sold HCT for WBNB");
        emit log_named_decimal_uint("alice HCT bought for 10 WBNB", got, 18);
        emit log_named_decimal_uint("alice WBNB from selling the rest", WBNB.balanceOf(alice), 18);
    }

    function _buy(address who, uint256 wbnbIn) internal {
        deal(address(WBNB), who, wbnbIn);
        vm.startPrank(who);
        WBNB.approve(address(ROUTER), wbnbIn);
        address[] memory path = new address[](2);
        path[0] = address(WBNB);
        path[1] = address(HCT);
        ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(wbnbIn, 0, path, who, block.timestamp);
        vm.stopPrank();
    }
}
