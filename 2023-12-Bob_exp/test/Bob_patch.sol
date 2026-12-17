// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {Bob} from "./Bob_exp.sol";

// Patch verification for the BOBO_BOY (BOB) exploit, BSC, Dec 2023.
//
// The fix (patch/fix.diff): BOBO_BOY._transfer() charged the buy fee and the sell fee in two
// independent `if` blocks. A transfer between two "market" addresses (the PancakePair and the
// PancakeRouter) ran both, crediting the recipient twice. The patched _transfer picks one fee
// (buy, else sell) and then debits `from` and credits `to` exactly once, on every path.
// patch/runtime/<address>.hex is the patched source (patch/src/BOBO_BOY.sol) compiled with the
// on-chain contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2023-12-Bob_exp -vv

interface IBOB {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function marketWallet() external view returns (address);
}

interface IWBNB {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function deposit() external payable;
    function approve(address, uint256) external returns (bool);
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

interface IPairSkim {
    function skim(address to) external;
}

contract BobPatchTest is Test {
    IBOB constant BOB = IBOB(0x700eE24c350739e323Dcf6A50Ae3E7A3329C86aE);
    IWBNB constant WBNB = IWBNB(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
    address constant PAIR = 0x7CafdAaa0ba0F471c800DBaca94bDB943311939d; // BOB/WBNB cakeLP
    address constant ROUTER = 0x10ED43C718714eb63d5aA57B78B54704E256024E;
    string constant PATCHED_RUNTIME = "patch/runtime/0x700ee24c350739e323dcf6a50ae3e7a3329c86ae.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 34_428_628 - 1);
        vm.label(address(BOB), "BOBO_BOY");
        vm.label(PAIR, "cakeLP");
        vm.label(ROUTER, "PancakeRouter");
    }

    function _applyPatch() internal {
        vm.etch(address(BOB), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the DeFiHackLabs exploit contract (test/Bob_exp.sol) drains WBNB from the pair.
    function test_vulnerable_exploitDrainsPool() public {
        uint256 pairWbnbBefore = WBNB.balanceOf(PAIR);
        Bob attacker = new Bob();
        attacker.testExploit();
        uint256 profit = WBNB.balanceOf(address(attacker));
        emit log_named_decimal_uint("vulnerable: attacker WBNB after repaying 100 WBNB", profit, 18);
        emit log_named_decimal_uint("vulnerable: pair WBNB before", pairWbnbBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair WBNB after", WBNB.balanceOf(PAIR), 18);
        assertGt(profit, 3 ether, "vulnerable BOB lets the attacker keep > 3 WBNB");
        assertLt(WBNB.balanceOf(PAIR), pairWbnbBefore - 2 ether, "pair loses its WBNB");
    }

    /// Buys 0.05 WBNB of BOB with the router itself as the recipient, as the exploit's
    /// swapTokensForExactTokens(..., router, ...) does: a pair -> router BOB transfer.
    /// Returns (BOB the pair paid out, BOB the router was credited).
    function _buyToRouter() internal returns (uint256 pairDebit, uint256 routerCredit) {
        address alice = makeAddr("alice");
        vm.deal(alice, 1 ether);
        vm.startPrank(alice);
        WBNB.deposit{value: 1 ether}();
        WBNB.approve(ROUTER, type(uint256).max);
        address[] memory path = new address[](2);
        path[0] = address(WBNB);
        path[1] = address(BOB);
        // The token's (unverified) controller only lets the pair "sell" (send BOB to another
        // market address) what it has "bought"; a pair -> pair skim registers a purchase, exactly
        // as in the exploit. So: buy BOB, push it to the pair, skim the pair to itself.
        IRouter(ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            0.1 ether, 0, path, alice, block.timestamp
        );
        BOB.transfer(PAIR, BOB.balanceOf(alice));
        IPairSkim(PAIR).skim(PAIR);
        uint256 pairBefore = BOB.balanceOf(PAIR);
        uint256 routerBefore = BOB.balanceOf(ROUTER);
        IRouter(ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            0.05 ether, 0, path, ROUTER, block.timestamp
        );
        vm.stopPrank();
        pairDebit = pairBefore - BOB.balanceOf(PAIR);
        routerCredit = BOB.balanceOf(ROUTER) - routerBefore;
    }

    /// Control for the mechanism: a pair -> router transfer credits the router almost twice.
    function test_vulnerable_pairToRouterDoubleCredit() public {
        (uint256 pairDebit, uint256 routerCredit) = _buyToRouter();
        emit log_named_decimal_uint("vulnerable: pair paid out BOB", pairDebit, 18);
        emit log_named_decimal_uint("vulnerable: router credited BOB", routerCredit, 18);
        assertEq(routerCredit, pairDebit + (pairDebit - (pairDebit * 3) / 100), "router gets amount + (amount - 3% fee)");
    }

    /// The same attack against the patched BOBO_BOY: no BOB is minted, so the attacker cannot
    /// repay the flash loan and the whole transaction reverts; the pair keeps its liquidity.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairWbnbBefore = WBNB.balanceOf(PAIR);
        uint256 pairBobBefore = BOB.balanceOf(PAIR);
        Bob attacker = new Bob();
        vm.expectRevert();
        attacker.testExploit();
        emit log_named_decimal_uint("patched: attacker WBNB", WBNB.balanceOf(address(attacker)), 18);
        emit log_named_decimal_uint("patched: pair WBNB after", WBNB.balanceOf(PAIR), 18);
        assertEq(WBNB.balanceOf(address(attacker)), 0, "attacker gains nothing");
        assertEq(WBNB.balanceOf(PAIR), pairWbnbBefore, "pair keeps its WBNB");
        assertEq(BOB.balanceOf(PAIR), pairBobBefore, "pair keeps its BOB");
    }

    /// Patched: the same pair -> router transfer credits exactly what the pair paid out.
    function test_patched_pairToRouterConservesBalances() public {
        _applyPatch();
        (uint256 pairDebit, uint256 routerCredit) = _buyToRouter();
        emit log_named_decimal_uint("patched: pair paid out BOB", pairDebit, 18);
        emit log_named_decimal_uint("patched: router credited BOB", routerCredit, 18);
        assertGt(pairDebit, 0);
        assertEq(routerCredit, pairDebit, "router credited exactly the amount, not ~2x");
    }

    /// Patched: honest buy, wallet-to-wallet transfer and sell work with the intended fees.
    function test_patched_buyTransferSellStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address carol = makeAddr("carol");
        address mw = BOB.marketWallet();
        vm.deal(alice, 1 ether);

        vm.startPrank(alice);
        WBNB.deposit{value: 1 ether}();
        WBNB.approve(ROUTER, type(uint256).max);
        address[] memory path = new address[](2);
        path[0] = address(WBNB);
        path[1] = address(BOB);
        uint256 pairBob = BOB.balanceOf(PAIR);
        IRouter(ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            0.1 ether, 0, path, alice, block.timestamp
        );
        uint256 bought = BOB.balanceOf(alice);
        assertGt(bought, 0, "buy delivers BOB");
        assertEq(pairBob - BOB.balanceOf(PAIR), bought, "buy: 0% fee, pair debited what alice got");

        // wallet-to-wallet: the original code moved nothing here (no branch ran)
        BOB.transfer(carol, bought / 2);
        assertEq(BOB.balanceOf(carol), bought / 2, "carol received");
        assertEq(BOB.balanceOf(alice), bought - bought / 2, "alice debited");

        // sell: 3% to marketWallet, 97% to the pair
        uint256 sellAmt = BOB.balanceOf(alice);
        pairBob = BOB.balanceOf(PAIR);
        uint256 mwBefore = BOB.balanceOf(mw);
        uint256 wbnbBefore = WBNB.balanceOf(alice);
        path[0] = address(BOB);
        path[1] = address(WBNB);
        _approveBobForRouter(alice);
        IRouter(ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            sellAmt, 0, path, alice, block.timestamp
        );
        vm.stopPrank();
        uint256 fee = (sellAmt * 3) / 100;
        assertEq(BOB.balanceOf(alice), 0, "alice sold everything");
        assertEq(BOB.balanceOf(mw) - mwBefore, fee, "3% sell fee to marketWallet");
        assertEq(BOB.balanceOf(PAIR) - pairBob, sellAmt - fee, "pair receives 97%");
        assertGt(WBNB.balanceOf(alice), wbnbBefore, "alice got WBNB back");
    }

    function _approveBobForRouter(address) internal {
        (bool ok,) = address(BOB).call(abi.encodeWithSignature("approve(address,uint256)", ROUTER, type(uint256).max));
        require(ok, "approve");
    }
}
