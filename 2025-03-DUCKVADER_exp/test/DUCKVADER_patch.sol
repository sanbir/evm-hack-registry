// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import "./DUCKVADER_exp.sol"; // the PoC's AttackContract (same attack), DUCKVADER / wETH / UNISWAP_ROUTER, interfaces

// Patch verification for the DUCKVADER free-mint (Base, March 2025).
//
// The fix (patch/fix.diff): buyTokens() no longer mints the whole maxSupply to any
// address whose shadow `_balances` entry is 0, and it requires amount > 0 with
// msg.value >= amount * 1 ether. The patched runtime in patch/runtime/<address>.hex is
// the patched source (patch/src/Contract.sol) compiled with the on-chain contract's exact
// compiler settings, immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2025-03-DUCKVADER_exp --match-path test/DUCKVADER_patch.sol -vv

interface IDUCKVADERFull is IDUCKVADER {
    function _balances(address) external view returns (uint256);
    function maxSupply() external view returns (uint256);
}

contract DUCKVADERPatchTest is Test {
    address constant PAIR = 0x5858CA3964458c29fD7EaC2c1bADa297b5d122Ab; // DUCKVADER/WETH UniswapV2 pair
    string constant PATCHED_RUNTIME = "patch/runtime/0xaa8f35183478b8eced5619521ac3eb3886e98c56.hex";
    IDUCKVADERFull constant TOKEN = IDUCKVADERFull(DUCKVADER);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8548", 27_445_835 - 1);
        vm.label(DUCKVADER, "DUCKVADER");
        vm.label(UNISWAP_ROUTER, "Uniswap: V2 Router02");
        vm.label(PAIR, "DUCKVADER/WETH pair");
    }

    receive() external payable {} // AttackContract sends the swap's ETH to its deployer (this test)

    /// The fork state already holds code at this test's first CREATE address (the PoC's own
    /// testExploit hits CreateCollision there), so the unchanged AttackContract is deployed with CREATE2.
    function _deployAttack() internal returns (AttackContract) {
        return new AttackContract{salt: bytes32(uint256(0xd0c4))}();
    }

    function _applyPatch() internal {
        vm.etch(DUCKVADER, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original code the same attack mints 11 x 1e30 DUCKVADER for free and drains WETH.
    function test_vulnerable_freeMintDrainsPool() public {
        uint256 poolWethBefore = IERC20(wETH).balanceOf(PAIR);
        uint256 supplyBefore = TOKEN.totalSupply();
        uint256 ethBefore = address(this).balance;

        AttackContract attackContract = _deployAttack();
        attackContract.attack();

        uint256 profit = address(this).balance - ethBefore;
        emit log_named_decimal_uint("vulnerable: attacker ETH profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: pool WETH lost", poolWethBefore - IERC20(wETH).balanceOf(PAIR), 18);
        emit log_named_uint("vulnerable: DUCKVADER minted for free", TOKEN.totalSupply() - supplyBefore);
        assertEq(TOKEN.totalSupply() - supplyBefore, 11 * TOKEN.maxSupply(), "11 free full-supply mints");
        assertGt(profit, 0.9 ether, "vulnerable DUCKVADER lets the attacker drain the pool");
    }

    /// The patched contract: the same attack reverts on its first buyTokens(0); nothing is minted or drained.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 poolWethBefore = IERC20(wETH).balanceOf(PAIR);
        uint256 poolTokenBefore = TOKEN.balanceOf(PAIR);
        uint256 supplyBefore = TOKEN.totalSupply();
        uint256 ethBefore = address(this).balance;

        AttackContract attackContract = _deployAttack();
        vm.expectRevert(bytes("Contract: payment required"));
        attackContract.attack();

        emit log_named_decimal_uint("patched: pool WETH after", IERC20(wETH).balanceOf(PAIR), 18);
        emit log_named_uint("patched: DUCKVADER totalSupply change", TOKEN.totalSupply() - supplyBefore);
        assertEq(address(this).balance, ethBefore, "attacker gains no ETH");
        assertEq(IERC20(wETH).balanceOf(PAIR), poolWethBefore, "pool keeps its WETH");
        assertEq(TOKEN.balanceOf(PAIR), poolTokenBefore, "pool DUCKVADER unchanged");
        assertEq(TOKEN.totalSupply(), supplyBefore, "no DUCKVADER minted");
        assertEq(TOKEN.balanceOf(address(attackContract)), 0, "attacker holds no DUCKVADER");
    }

    /// The patched buyTokens(): a paid buy is still accepted and recorded, but mints nothing; an unpaid one reverts.
    function test_patched_buyTokensMintsNothingFree() public {
        _applyPatch();
        address alice = makeAddr("alice");
        vm.deal(alice, 2 ether);
        uint256 supplyBefore = TOKEN.totalSupply();

        vm.prank(alice);
        vm.expectRevert(bytes("Contract: payment required"));
        TOKEN.buyTokens{value: 1 ether}(0); // zero amount

        vm.prank(alice);
        vm.expectRevert(bytes("Contract: payment required"));
        TOKEN.buyTokens{value: 0.5 ether}(1); // underpaid

        vm.prank(alice);
        TOKEN.buyTokens{value: 1 ether}(1);
        assertEq(TOKEN._balances(alice), 1, "the paid buy is recorded in buyTokens' ledger");
        assertEq(TOKEN.balanceOf(alice), 0, "no free full-supply mint");
        assertEq(TOKEN.totalSupply(), supplyBefore, "totalSupply unchanged");
    }

    /// The patch leaves the token itself working: transfers and fee-on-transfer sells into the pool.
    function test_patched_transfersAndSellsStillWork() public {
        _applyPatch();
        address bob = makeAddr("bob");
        address carol = makeAddr("carol");
        deal(DUCKVADER, bob, 1e28);

        vm.prank(bob);
        TOKEN.transfer(carol, 1e27);
        assertEq(TOKEN.balanceOf(carol), 1e27, "plain transfer works");

        address[] memory path = new address[](2);
        path[0] = DUCKVADER;
        path[1] = wETH;
        uint256 bobEthBefore = bob.balance;
        vm.startPrank(bob);
        TOKEN.approve(UNISWAP_ROUTER, type(uint256).max);
        IRouter(payable(UNISWAP_ROUTER)).swapExactTokensForETHSupportingFeeOnTransferTokens(
            1e27, 0, path, bob, block.timestamp
        );
        vm.stopPrank();
        emit log_named_decimal_uint("patched: bob ETH from a 1e27 DUCKVADER sell", bob.balance - bobEthBefore, 18);
        assertGt(bob.balance, bobEthBefore, "sell into the pool pays out ETH");
    }
}
