// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {AttackerC} from "./DOGGO_exp.sol";

// Patch verification for the DOGGO token (Sep 2024) tax-swap self-sandwich.
//
// The fix (patch/fix.diff): DOGGO's automatic tax swap in _transfer() only runs when the
// DOGGO/WETH V2 pair has not traded yet in the current block (its blockTimestampLast is not
// block.timestamp). The swap sells the contract's DOGGO with amountOutMin = 0, so it must not
// run against reserves the caller has just moved; in that case the tax is left for a later sell.
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/DOGGO.sol)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground runs
// in "Patched" mode.
//
// The attack is the DeFiHackLabs exploit contract AttackerC from test/DOGGO_exp.sol, unchanged.
//
// Run offline: _shared/run_poc.sh 2024-09-DOGGO_exp --match-path test/DOGGO_patch.sol -vv

interface IDoggo {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
    function _taxSwapThreshold() external view returns (uint256);
    function _maxTaxSwap() external view returns (uint256);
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

IDoggo constant D_DOGGO = IDoggo(0x240Cd7b53d364a208eD41f8cEd4965D11F571B7a);
IWeth constant D_WETH = IWeth(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
IV2Router constant D_ROUTER = IV2Router(0x7a250d5630B4cF539739dF2C5dAcb4c659F2488D);
address constant D_PAIR = 0x7EB6D3466600b4857eb60a19e0d2115e65aa815e;
address constant D_ATTACKER = 0x7248939f65bdd23Aab9eaaB1bc4A4F909567486e;

contract DoggoPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x240cd7b53d364a208ed41f8ced4965d11f571b7a.hex";
    uint256 constant SEED = 378; // wei, as in test/DOGGO_exp.sol
    bytes32 constant UNI_PAIR_SLOT = 0x0000000000000000000000017eb6d3466600b4857eb60a19e0d2115e65aa815e;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 20794802);
        deal(D_ATTACKER, SEED);
        // The sparse fork dump never captured DOGGO's slot 23 (uniswapV2Pair | tradingOpen): the
        // original _transfer() never reads it, the patched one does. Restore the real on-chain value
        // (pair 0x7EB6...815e, tradingOpen = true; written only by the constructor and the one-time
        // enableTrading()). The Playground's Patched mode applies the same storageOverrides entry.
        vm.store(address(D_DOGGO), bytes32(uint256(23)), UNI_PAIR_SLOT);
        vm.label(address(D_DOGGO), "DOGGO");
        vm.label(address(D_WETH), "WETH");
        vm.label(D_PAIR, "DOGGO/WETH V2 pair");
    }

    function _applyPatch() internal {
        vm.etch(address(D_DOGGO), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _taxWallet() internal view returns (address) {
        // Ownable._owner is slot 0; DOGGO: _balances 1, _allowances 2, isExile 3, marketPair 4,
        // perBuyCount 5, _taxWallet 6
        return address(uint160(uint256(vm.load(address(D_DOGGO), bytes32(uint256(6))))));
    }

    /// Same calls as ContractTest.testPoC(). The fork state already has code at the attacker's
    /// next CREATE address (CreateCollision), so AttackerC is deployed with CREATE2 and a fixed salt.
    function _deployAndAttack(bool expectRevert) internal returns (AttackerC attC) {
        vm.startPrank(D_ATTACKER, D_ATTACKER);
        attC = new AttackerC{salt: bytes32(uint256(0xD0660))}();
        deal(address(attC), SEED);
        if (expectRevert) vm.expectRevert(bytes("UniswapV2Router: EXCESSIVE_INPUT_AMOUNT"));
        attC.attack{value: SEED}();
        vm.stopPrank();
    }

    /// Control: the unpatched token lets the attacker sandwich its own tax swap.
    function test_vulnerable_taxSwapSandwichDrainsPool() public {
        uint256 pairWethBefore = D_WETH.balanceOf(D_PAIR);
        uint256 taxBefore = D_DOGGO.balanceOf(address(D_DOGGO));
        _deployAndAttack(false);
        emit log_named_decimal_uint("vulnerable: attacker ETH after", D_ATTACKER.balance, 18);
        emit log_named_decimal_uint("vulnerable: DOGGO contract tax balance before", taxBefore, 9);
        emit log_named_decimal_uint(
            "vulnerable: DOGGO contract tax balance after", D_DOGGO.balanceOf(address(D_DOGGO)), 9
        );
        emit log_named_decimal_uint("vulnerable: V2 pair WETH before", pairWethBefore, 18);
        emit log_named_decimal_uint("vulnerable: V2 pair WETH after", D_WETH.balanceOf(D_PAIR), 18);
        assertGt(D_ATTACKER.balance, 2.7 ether, "vulnerable DOGGO should be exploited");
    }

    /// The same attack against the patched token: the tax swap no longer fires mid-attack, the
    /// buy-back cannot be paid and the whole attack reverts; nothing leaves the pair.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairWethBefore = D_WETH.balanceOf(D_PAIR);
        uint256 pairDoggoBefore = D_DOGGO.balanceOf(D_PAIR);
        uint256 taxBefore = D_DOGGO.balanceOf(address(D_DOGGO));
        address taxWallet = _taxWallet();
        uint256 taxWalletEthBefore = taxWallet.balance;

        _deployAndAttack(true);

        emit log_named_decimal_uint("patched: attacker ETH after", D_ATTACKER.balance, 18);
        emit log_named_decimal_uint("patched: V2 pair WETH", D_WETH.balanceOf(D_PAIR), 18);
        emit log_named_decimal_uint("patched: DOGGO contract tax balance", D_DOGGO.balanceOf(address(D_DOGGO)), 9);
        assertLe(D_ATTACKER.balance, SEED, "attacker must not profit");
        assertEq(D_WETH.balanceOf(D_PAIR), pairWethBefore, "pair WETH unchanged");
        assertEq(D_DOGGO.balanceOf(D_PAIR), pairDoggoBefore, "pair DOGGO unchanged");
        assertEq(D_DOGGO.balanceOf(address(D_DOGGO)), taxBefore, "tax balance not dumped");
        assertEq(taxWallet.balance, taxWalletEthBefore, "no tax swap ran");
    }

    function _sell(address seller, uint256 amount) internal returns (uint256 wethOut) {
        address[] memory path = new address[](2);
        path[0] = address(D_DOGGO);
        path[1] = address(D_WETH);
        uint256 before = D_WETH.balanceOf(seller);
        vm.startPrank(seller);
        D_DOGGO.approve(address(D_ROUTER), amount);
        D_ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(amount, 0, path, seller, block.timestamp);
        vm.stopPrank();
        wethOut = D_WETH.balanceOf(seller) - before;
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
        (,, uint32 last) = IV2Pair(D_PAIR).getReserves();
        assertTrue(last != uint32(block.timestamp), "pair untouched in this block");

        // Tax has accrued above the threshold; an honest holder sells.
        uint256 threshold = D_DOGGO._taxSwapThreshold();
        uint256 accrued = threshold + 3e17;
        deal(address(D_DOGGO), address(D_DOGGO), accrued);
        address alice = makeAddr("alice");
        uint256 lot = 1e17; // 100M DOGGO
        deal(address(D_DOGGO), alice, 2 * lot);
        address taxWallet = _taxWallet();
        uint256 taxEthBefore = taxWallet.balance;

        uint256 out1 = _sell(alice, lot);
        uint256 swapped = accrued - D_DOGGO.balanceOf(address(D_DOGGO));
        emit log_named_decimal_uint("patched: tax DOGGO swapped on first sell", swapped, 9);
        emit log_named_decimal_uint("patched: ETH to tax wallet", taxWallet.balance - taxEthBefore, 18);
        emit log_named_decimal_uint("patched: alice WETH from first sell", out1, 18);
        assertEq(swapped, lot, "tax swap sold min(amount, balance, maxTaxSwap)");
        assertGt(taxWallet.balance, taxEthBefore, "tax wallet received ETH");
        assertGt(out1, 0, "alice was paid");

        // Second sell in the same block: the pair already traded, so the tax swap waits.
        uint256 taxBalance = D_DOGGO.balanceOf(address(D_DOGGO));
        assertGt(taxBalance, threshold, "still above the threshold");
        uint256 taxEthMid = taxWallet.balance;
        uint256 out2 = _sell(alice, lot);
        emit log_named_decimal_uint("patched: alice WETH from second sell", out2, 18);
        assertGt(out2, 0, "second sell still works");
        assertEq(D_DOGGO.balanceOf(address(D_DOGGO)), taxBalance, "tax swap deferred within the block");
        assertEq(taxWallet.balance, taxEthMid, "no tax ETH within the block");
        assertEq(D_DOGGO.balanceOf(alice), 0, "alice sold everything");

        // Next block: the deferred tax swap runs again on the first sell.
        _nextBlock();
        deal(address(D_DOGGO), alice, lot);
        _sell(alice, lot);
        assertEq(D_DOGGO.balanceOf(address(D_DOGGO)), taxBalance - lot, "tax swap resumes next block");
        assertGt(taxWallet.balance, taxEthMid, "tax wallet paid again");
    }
}
