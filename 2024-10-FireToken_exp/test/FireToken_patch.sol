// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";
// Reuses the DeFiHackLabs attack contracts (AttackerC / AttackerC2) and addresses unchanged.
import {IERC20, AttackerC, AAVEPool, weth, UniswapV2Router02, FIRE, UniPairWETHFIRE} from "./FireToken_exp.sol";

// Patch verification for the FireToken (Oct 2024) burn-from-pair + sync() drain.
//
// The fix (patch/fix.diff): on a sell, FireToken._transfer no longer subtracts the
// sold amount from the Uniswap pair's balance, credits it to the dead address and
// calls pair.sync(). The pair's FIRE reserve then changes only through the pair's
// own swap/mint/burn, so the constant product cannot be shrunk from outside.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/FireToken.sol) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the
// same code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2024-10-FireToken_exp --match-path test/FireToken_patch.sol -vv

interface IPair {
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);
}

interface IRouter {
    function swapExactETHForTokensSupportingFeeOnTransferTokens(
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external payable;
    function swapExactTokensForETHSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

contract FireTokenPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x18775475f50557b96c63e8bbf7d75bfeb412082d.hex";
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;
    bytes32 constant SALT = bytes32(uint256(0xf12e));

    address attacker = makeAddr("attacker");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 20_869_375 - 1);
        vm.label(FIRE, "FireToken");
        vm.label(UniPairWETHFIRE, "FIRE/WETH pair");
    }

    function _applyPatch() internal {
        bytes memory code = vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME)));
        vm.etch(FIRE, code);
    }

    function _pairWeth() internal view returns (uint256) {
        return IERC20(weth).balanceOf(UniPairWETHFIRE);
    }

    /// Control: the unpatched token lets the attacker drain the pair's WETH.
    function test_vulnerable_exploitDrainsPair() public {
        uint256 pairWethBefore = _pairWeth();
        vm.startPrank(attacker);
        AttackerC attackerC = new AttackerC{salt: SALT}(); // CREATE2: the fork state already has code at the CREATE address
        attackerC.attack();
        vm.stopPrank();
        emit log_named_decimal_uint("vulnerable: attacker profit (ETH)", attacker.balance, 18);
        emit log_named_decimal_uint("vulnerable: pair WETH before", pairWethBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair WETH after", _pairWeth(), 18);
        assertEq(attacker.balance, 8_455_579_282_353_765_833, "vulnerable token: 8.4556 ETH profit");
        assertLt(_pairWeth(), pairWethBefore, "pair lost WETH");
    }

    /// The patched token: the same attack reverts and the pair keeps its WETH and FIRE.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairWethBefore = _pairWeth();
        uint256 pairFireBefore = IERC20(FIRE).balanceOf(UniPairWETHFIRE);
        uint256 deadBefore = IERC20(FIRE).balanceOf(DEAD);

        vm.startPrank(attacker);
        AttackerC attackerC = new AttackerC{salt: SALT}(); // CREATE2: the fork state already has code at the CREATE address
        vm.expectRevert(bytes(""));
        attackerC.attack();
        vm.stopPrank();

        emit log_named_decimal_uint("patched: attacker balance (ETH)", attacker.balance, 18);
        emit log_named_decimal_uint("patched: pair WETH after", _pairWeth(), 18);
        emit log_named_decimal_uint("patched: pair FIRE after", IERC20(FIRE).balanceOf(UniPairWETHFIRE), 9);
        assertEq(attacker.balance, 0, "attacker gains nothing");
        assertEq(_pairWeth(), pairWethBefore, "pair keeps its WETH");
        assertEq(IERC20(FIRE).balanceOf(UniPairWETHFIRE), pairFireBefore, "pair keeps its FIRE");
        assertEq(IERC20(FIRE).balanceOf(DEAD), deadBefore, "nothing burned out of the pair");
    }

    /// The patched token still trades: an honest buy and sell go through the router, a sell
    /// no longer burns anything out of the pair, and the pair's reserves match its balances.
    function test_patched_buyAndSellStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        vm.deal(alice, 1 ether);
        uint256 deadBefore = IERC20(FIRE).balanceOf(DEAD);

        address[] memory buyPath = new address[](2);
        buyPath[0] = weth;
        buyPath[1] = FIRE;
        vm.prank(alice);
        IRouter(UniswapV2Router02).swapExactETHForTokensSupportingFeeOnTransferTokens{value: 0.1 ether}(
            0, buyPath, alice, block.timestamp
        );
        uint256 bought = IERC20(FIRE).balanceOf(alice);
        emit log_named_decimal_uint("patched: alice bought FIRE", bought, 9);
        assertGt(bought, 0, "buy delivers FIRE");

        (uint112 r0Before,,) = IPair(UniPairWETHFIRE).getReserves();
        address[] memory sellPath = new address[](2);
        sellPath[0] = FIRE;
        sellPath[1] = weth;
        uint256 ethBefore = alice.balance;
        vm.startPrank(alice);
        IERC20(FIRE).approve(UniswapV2Router02, bought);
        IRouter(UniswapV2Router02).swapExactTokensForETHSupportingFeeOnTransferTokens(
            bought, 0, sellPath, alice, block.timestamp
        );
        vm.stopPrank();

        (uint112 r0After, uint112 r1After,) = IPair(UniPairWETHFIRE).getReserves();
        emit log_named_decimal_uint("patched: alice ETH from sell", alice.balance - ethBefore, 18);
        assertEq(IERC20(FIRE).balanceOf(alice), 0, "alice sold everything");
        assertGt(alice.balance, ethBefore, "sell pays ETH");
        assertGt(r0After, r0Before, "sold FIRE stays in the pair (no burn from the pool)");
        assertEq(IERC20(FIRE).balanceOf(DEAD), deadBefore, "no pool tokens sent to the dead address");
        assertEq(uint256(r0After), IERC20(FIRE).balanceOf(UniPairWETHFIRE), "FIRE reserve == balance");
        assertEq(uint256(r1After), _pairWeth(), "WETH reserve == balance");
    }
}
