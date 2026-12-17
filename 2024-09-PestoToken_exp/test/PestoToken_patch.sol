// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {AttackerC} from "./PestoToken_exp.sol";

// Patch verification for the PESTO token (Sep 2024) tax-swap self-sandwich.
//
// The fix (patch/fix.diff): PESTO's automatic tax swap in _transfer() only runs when the
// PESTO/WETH V2 pair has not traded yet in the current block (its blockTimestampLast is not
// block.timestamp). The swap sells the contract's PESTO with amountOutMin = 0, so it must not
// run against reserves the caller has just moved; in that case the tax is left for a later sell.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/PestoTheBabyKingPenguin.sol) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the
// EVM Playground runs in "Patched" mode.
//
// The attack is the DeFiHackLabs exploit contract AttackerC from test/PestoToken_exp.sol, unchanged.
//
// Run offline: _shared/run_poc.sh 2024-09-PestoToken_exp --match-path test/PestoToken_patch.sol -vv

interface IPesto {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function _taxSwapThreshold() external view returns (uint256);
}

interface IWeth {
    function balanceOf(address) external view returns (uint256);
}

interface IV2Pair {
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);
}

interface IV2Router {
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

IPesto constant P_PESTO = IPesto(0xE81C4A73bfDdb1dDADF7d64734061bE58d4c0b4C);
IWeth constant P_WETH = IWeth(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
IV2Router constant P_ROUTER = IV2Router(0x7a250d5630B4cF539739dF2C5dAcb4c659F2488D);
address constant P_PAIR = 0xBc6a213cbB34424670548eF4B3388f5FDBd07992;
address constant P_ATTACKER = 0x7248939f65bdd23Aab9eaaB1bc4A4F909567486e;

contract PestoPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xe81c4a73bfddb1ddadf7d64734061be58d4c0b4c.hex";
    uint256 constant SEED = 459; // wei, as in test/PestoToken_exp.sol (4.59e-16 ether)

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 20811949 - 1);
        deal(P_ATTACKER, SEED);
        vm.label(address(P_PESTO), "PESTO");
        vm.label(address(P_WETH), "WETH");
        vm.label(P_PAIR, "PESTO/WETH V2 pair");
    }

    function _applyPatch() internal {
        vm.etch(address(P_PESTO), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _taxWallet() internal view returns (address) {
        // Ownable._owner is slot 0; PESTO: _balances 1, _allowances 2, _isExcludedFromFee 3, bots 4, _taxWallet 5
        return address(uint160(uint256(vm.load(address(P_PESTO), bytes32(uint256(5))))));
    }

    /// The attack transaction was mined in block 20811949 (timestamp 1727078363), one slot after
    /// the fork block 20811948 (1727078351). The PESTO/WETH pair itself traded in the fork block, so
    /// at the fork block's timestamp the patched check would already see "traded in this block"
    /// before the attack touches the pair. Moving to the real attack block makes the attacker's own
    /// first sell the thing that trips the check. No state changes: only block.number/timestamp.
    function _toAttackBlock() internal {
        vm.roll(20811949);
        vm.warp(1727078363);
    }

    /// Same calls as ContractTest.testPoC(). The fork state already has code at the attacker's
    /// next CREATE address (CreateCollision), so AttackerC is deployed with CREATE2 and a fixed salt.
    function _deployAndAttack(bool expectRevert) internal returns (AttackerC attC) {
        vm.startPrank(P_ATTACKER, P_ATTACKER);
        attC = new AttackerC{salt: bytes32(uint256(0x9E5707))}();
        if (expectRevert) vm.expectRevert(bytes("UniswapV2Router: EXCESSIVE_INPUT_AMOUNT"));
        attC.attack{value: SEED}();
        vm.stopPrank();
    }

    /// Control: the unpatched token lets the attacker sandwich its own tax swap.
    function test_vulnerable_taxSwapSandwichDrainsPool() public {
        _toAttackBlock();
        uint256 pairWethBefore = P_WETH.balanceOf(P_PAIR);
        uint256 taxBefore = P_PESTO.balanceOf(address(P_PESTO));
        address taxWallet = _taxWallet();
        uint256 taxWalletEthBefore = taxWallet.balance;
        _deployAndAttack(false);
        emit log_named_decimal_uint("vulnerable: attacker ETH after", P_ATTACKER.balance, 18);
        emit log_named_decimal_uint("vulnerable: PESTO contract tax balance before (raw / 1e18)", taxBefore, 18);
        emit log_named_decimal_uint(
            "vulnerable: PESTO contract tax balance after (raw / 1e18)", P_PESTO.balanceOf(address(P_PESTO)), 18
        );
        emit log_named_decimal_uint("vulnerable: ETH to tax wallet", taxWallet.balance - taxWalletEthBefore, 18);
        emit log_named_decimal_uint("vulnerable: V2 pair WETH before", pairWethBefore, 18);
        emit log_named_decimal_uint("vulnerable: V2 pair WETH after", P_WETH.balanceOf(P_PAIR), 18);
        assertGt(P_ATTACKER.balance, 0.5 ether, "vulnerable PESTO should be exploited");
        assertLt(P_WETH.balanceOf(P_PAIR), pairWethBefore, "pair lost WETH");
    }

    function _assertAttackBlocked() internal {
        uint256 pairWethBefore = P_WETH.balanceOf(P_PAIR);
        uint256 pairPestoBefore = P_PESTO.balanceOf(P_PAIR);
        uint256 taxBefore = P_PESTO.balanceOf(address(P_PESTO));
        address taxWallet = _taxWallet();
        uint256 taxWalletEthBefore = taxWallet.balance;

        _deployAndAttack(true);

        emit log_named_decimal_uint("patched: attacker ETH after", P_ATTACKER.balance, 18);
        emit log_named_decimal_uint("patched: V2 pair WETH", P_WETH.balanceOf(P_PAIR), 18);
        emit log_named_decimal_uint("patched: PESTO contract tax balance (raw / 1e18)", P_PESTO.balanceOf(address(P_PESTO)), 18);
        assertLe(P_ATTACKER.balance, SEED, "attacker must not profit");
        assertEq(P_WETH.balanceOf(P_PAIR), pairWethBefore, "pair WETH unchanged");
        assertEq(P_PESTO.balanceOf(P_PAIR), pairPestoBefore, "pair PESTO unchanged");
        assertEq(P_PESTO.balanceOf(address(P_PESTO)), taxBefore, "tax balance not dumped");
        assertEq(taxWallet.balance, taxWalletEthBefore, "no tax swap ran");
    }

    /// The same attack against the patched token, in the real attack block: the attacker's first
    /// sell updates the pair, so the tax swap no longer fires mid-attack, the buy-back cannot be paid
    /// and the whole attack reverts; nothing leaves the pair.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        _toAttackBlock();
        (,, uint32 last) = IV2Pair(P_PAIR).getReserves();
        assertTrue(last != uint32(block.timestamp), "pair has not traded in the attack block yet");
        _assertAttackBlocked();
    }

    /// The same attack at the fork block's own timestamp (how the EVM Playground replays it): the
    /// pair already traded in this block, the tax swap is skipped the same way.
    function test_patched_exploitBlockedAtForkTimestamp() public {
        _applyPatch();
        (,, uint32 last) = IV2Pair(P_PAIR).getReserves();
        assertEq(last, uint32(block.timestamp), "pair traded in the fork block");
        _assertAttackBlocked();
    }

    function _sell(address seller, uint256 amount) internal returns (uint256 wethOut) {
        address[] memory path = new address[](2);
        path[0] = address(P_PESTO);
        path[1] = address(P_WETH);
        uint256 before = P_WETH.balanceOf(seller);
        vm.startPrank(seller);
        P_PESTO.approve(address(P_ROUTER), amount);
        P_ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(amount, 0, path, seller, block.timestamp);
        vm.stopPrank();
        wethOut = P_WETH.balanceOf(seller) - before;
    }

    function _nextBlock() internal {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 12);
    }

    /// The patched token still sells its tax: the first sell of a block triggers the tax swap as
    /// before, later sells in the same block still go through (the tax just waits), and the next
    /// block's first sell swaps it again.
    function test_patched_taxSwapRunsOnFirstSellOfBlock() public {
        _applyPatch();
        _nextBlock();
        (,, uint32 last) = IV2Pair(P_PAIR).getReserves();
        assertTrue(last != uint32(block.timestamp), "pair untouched in this block");

        // Tax has accrued above the threshold; an honest holder sells.
        uint256 threshold = P_PESTO._taxSwapThreshold();
        uint256 accrued = threshold + 3e18;
        deal(address(P_PESTO), address(P_PESTO), accrued);
        address alice = makeAddr("alice");
        uint256 lot = 1e18;
        deal(address(P_PESTO), alice, 2 * lot);
        address taxWallet = _taxWallet();
        uint256 taxEthBefore = taxWallet.balance;

        uint256 out1 = _sell(alice, lot);
        uint256 swapped = accrued - P_PESTO.balanceOf(address(P_PESTO));
        emit log_named_decimal_uint("patched: tax PESTO swapped on first sell (raw / 1e18)", swapped, 18);
        emit log_named_decimal_uint("patched: ETH to tax wallet", taxWallet.balance - taxEthBefore, 18);
        emit log_named_decimal_uint("patched: alice WETH from first sell", out1, 18);
        assertEq(swapped, lot, "tax swap sold min(amount, balance, maxTaxSwap)");
        assertGt(taxWallet.balance, taxEthBefore, "tax wallet received ETH");
        assertGt(out1, 0, "alice was paid");

        // Second sell in the same block: the pair already traded, so the tax swap waits.
        uint256 taxBalance = P_PESTO.balanceOf(address(P_PESTO));
        assertGt(taxBalance, threshold, "still above the threshold");
        uint256 taxEthMid = taxWallet.balance;
        uint256 out2 = _sell(alice, lot);
        emit log_named_decimal_uint("patched: alice WETH from second sell", out2, 18);
        assertGt(out2, 0, "second sell still works");
        assertEq(P_PESTO.balanceOf(address(P_PESTO)), taxBalance, "tax swap deferred within the block");
        assertEq(taxWallet.balance, taxEthMid, "no tax ETH within the block");
        assertEq(P_PESTO.balanceOf(alice), 0, "alice sold everything");

        // Next block: the deferred tax swap runs again on the first sell.
        _nextBlock();
        deal(address(P_PESTO), alice, lot);
        _sell(alice, lot);
        assertEq(P_PESTO.balanceOf(address(P_PESTO)), taxBalance - lot, "tax swap resumes next block");
        assertGt(taxWallet.balance, taxEthMid, "tax wallet paid again");
    }
}
