// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {AttackerC, HANA, attacker, weth9, UniswapV2Router02} from "./HANAToken_exp.sol";

// Patch verification for the HANA token (Sep 2024) tax-swap sandwich.
//
// The fix (patch/fix.diff): HANA's automatic tax swap in _transfer() (both the `if` and the
// identical `else if` branch) only runs when the HANA/WETH V2 pair has not traded yet in the
// current block (its blockTimestampLast is not block.timestamp). The swap sells the contract's
// HANA with amountOutMin = 0, so it must not run against reserves the caller has just moved; in
// that case the tax is left for a sell in a later block.
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/HANA.sol)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground runs
// in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2024-09-HANAToken_exp -vv

interface IV2Pair {
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);
}

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface IRouterMin {
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256,
        uint256,
        address[] calldata,
        address,
        uint256
    ) external;
}

contract HANATokenPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xb3912b20b3abc78c15e85e13ec0bf334fbb924f7.hex";
    address constant PAIR = 0xE7b4e528308c84FD6698906b6224615E9e30d236;
    uint256 constant TAX_SWAP_THRESHOLD = 100_000_000 * 1e9;
    // HANA slot 23 packs `address uniswapV2Pair` with `bool tradingOpen` (byte 20). The sparse
    // fork dump lacks it because the original code never reads it in this run; the fix reads
    // uniswapV2Pair. Real value at block 20,827,436 (`cast storage <HANA> 23 --block 20827436`):
    // the pair address with tradingOpen = true.
    bytes32 constant SLOT23_VALUE = 0x000000000000000000000001e7b4e528308c84fd6698906b6224615e9e30d236;

    // The fork state already has code at the attacker's next CREATE address (the original
    // testPoC() fails with CreateCollision), so the attack contract is deployed with CREATE2.
    bytes32 constant ATTACKER_SALT = keccak256("HANAToken_patch");

    IERC20Min constant hana = IERC20Min(HANA);
    IERC20Min constant weth = IERC20Min(weth9);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 20827436);
        vm.store(HANA, bytes32(uint256(23)), SLOT23_VALUE);
        deal(attacker, 3.9e-16 ether);
        vm.label(HANA, "HANA");
        vm.label(weth9, "WETH");
        vm.label(PAIR, "HANA/WETH V2 pair");
    }

    function _applyPatch() internal {
        vm.etch(HANA, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _taxWallet() internal view returns (address) {
        // Ownable._owner 0, _balances 1, _allowances 2, isExile 3, marketPair 4, perBuyCount 5, _taxWallet 6
        return address(uint160(uint256(vm.load(HANA, bytes32(uint256(6))))));
    }

    function _attack() internal returns (AttackerC attC) {
        vm.startPrank(attacker, attacker);
        attC = new AttackerC{salt: ATTACKER_SALT}();
        attC.attack{value: 3.9e-16 ether}();
        vm.stopPrank();
    }

    /// Control: the unpatched token lets the attacker sandwich its own forced tax dump.
    function test_vulnerable_taxSwapSandwichPaysAttacker() public {
        uint256 ethBefore = attacker.balance;
        uint256 pairWethBefore = weth.balanceOf(PAIR);
        uint256 taxBefore = hana.balanceOf(HANA);
        uint256 taxWalletBefore = _taxWallet().balance;
        _attack();
        emit log_named_decimal_uint("vulnerable: attacker ETH gain", attacker.balance - ethBefore, 18);
        emit log_named_decimal_uint("vulnerable: HANA contract tax before", taxBefore, 9);
        emit log_named_decimal_uint("vulnerable: HANA contract tax after", hana.balanceOf(HANA), 9);
        emit log_named_decimal_uint("vulnerable: ETH to tax wallet", _taxWallet().balance - taxWalletBefore, 18);
        emit log_named_decimal_uint("vulnerable: V2 pair WETH before", pairWethBefore, 18);
        emit log_named_decimal_uint("vulnerable: V2 pair WETH after", weth.balanceOf(PAIR), 18);
        assertEq(attacker.balance - ethBefore, 108334790875911824 - 390, "vulnerable HANA should be exploited");
    }

    /// The same attack against the patched token: the tax swap no longer fires mid-attack, the
    /// buy-back costs more WETH than the attacker holds and the whole attack reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 ethBefore = attacker.balance;
        uint256 pairWethBefore = weth.balanceOf(PAIR);
        uint256 pairHanaBefore = hana.balanceOf(PAIR);
        uint256 taxBefore = hana.balanceOf(HANA);
        uint256 taxWalletBefore = _taxWallet().balance;

        vm.startPrank(attacker, attacker);
        AttackerC attC = new AttackerC{salt: ATTACKER_SALT}();
        vm.expectRevert(bytes("UniswapV2Router: EXCESSIVE_INPUT_AMOUNT"));
        attC.attack{value: 3.9e-16 ether}();
        vm.stopPrank();

        emit log_named_decimal_uint("patched: attacker ETH", attacker.balance, 18);
        emit log_named_decimal_uint("patched: V2 pair WETH", weth.balanceOf(PAIR), 18);
        emit log_named_decimal_uint("patched: HANA contract tax", hana.balanceOf(HANA), 9);
        assertEq(attacker.balance, ethBefore, "attacker must not profit");
        assertEq(weth.balanceOf(address(attC)), 0, "attacker contract holds no WETH");
        assertEq(weth.balanceOf(PAIR), pairWethBefore, "pair WETH unchanged");
        assertEq(hana.balanceOf(PAIR), pairHanaBefore, "pair HANA unchanged");
        assertEq(hana.balanceOf(HANA), taxBefore, "tax balance not dumped");
        assertEq(_taxWallet().balance, taxWalletBefore, "no tax swap ran");
    }

    function _sell(address seller, uint256 amount) internal returns (uint256 wethOut) {
        address[] memory path = new address[](2);
        path[0] = HANA;
        path[1] = weth9;
        uint256 before = weth.balanceOf(seller);
        vm.startPrank(seller);
        hana.approve(UniswapV2Router02, amount);
        IRouterMin(UniswapV2Router02).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            amount, 0, path, seller, block.timestamp
        );
        vm.stopPrank();
        wethOut = weth.balanceOf(seller) - before;
    }

    /// The patched token still sells its tax: the first sell of a block triggers the tax swap as
    /// before, later sells in the same block still go through (the tax just waits), and the next
    /// block's first sell swaps again.
    function test_patched_taxSwapRunsOnFirstSellOfBlock() public {
        _applyPatch();
        // A fresh block in which the pair has not traded yet.
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 12);
        (,, uint32 last) = IV2Pair(PAIR).getReserves();
        assertTrue(last != uint32(block.timestamp), "pair untouched in this block");

        // Tax has accrued above the threshold; an honest holder sells.
        uint256 accrued = TAX_SWAP_THRESHOLD + 10_000_000 * 1e9;
        deal(HANA, HANA, accrued);
        address alice = makeAddr("alice");
        deal(HANA, alice, 2_000_000 * 1e9);
        address taxWallet = _taxWallet();
        uint256 taxEthBefore = taxWallet.balance;

        uint256 out1 = _sell(alice, 1_000_000 * 1e9);
        uint256 swapped = accrued - hana.balanceOf(HANA);
        emit log_named_decimal_uint("patched: tax HANA swapped on first sell", swapped, 9);
        emit log_named_decimal_uint("patched: ETH to tax wallet", taxWallet.balance - taxEthBefore, 18);
        emit log_named_decimal_uint("patched: alice WETH from first sell", out1, 18);
        assertEq(swapped, 1_000_000 * 1e9, "tax swap sold min(amount, balance, maxTaxSwap)");
        assertGt(taxWallet.balance, taxEthBefore, "tax wallet received ETH");
        assertGt(out1, 0, "alice was paid");

        // Second sell in the same block: the pair already traded, so the tax swap waits.
        uint256 taxBalance = hana.balanceOf(HANA);
        assertGt(taxBalance, TAX_SWAP_THRESHOLD, "still above the threshold");
        uint256 out2 = _sell(alice, 1_000_000 * 1e9);
        emit log_named_decimal_uint("patched: alice WETH from second sell", out2, 18);
        assertGt(out2, 0, "second sell still works");
        assertEq(hana.balanceOf(HANA), taxBalance, "tax swap deferred within the block");
        assertEq(hana.balanceOf(alice), 0, "alice sold everything");

        // Next block: the deferred tax swap runs again on the first sell.
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 12);
        deal(HANA, alice, 500_000 * 1e9);
        _sell(alice, 500_000 * 1e9);
        assertEq(hana.balanceOf(HANA), taxBalance - 500_000 * 1e9, "tax swap resumes next block");
    }
}
