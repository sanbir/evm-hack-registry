// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./2023-08-EarningFram.sol"; // the Playground's standalone exploit (same calls as EarningFram_exp.sol)

// Patch verification for the EarningFarm EFVault (Aug 2023) withdraw reentrancy.
//
// The fix (patch/fix.diff): EFVault.withdraw() clamps and burns the caller's shares
// BEFORE IController(controller).withdraw(assets, receiver) pushes ETH to `receiver`,
// instead of after. The patched runtime in patch/runtime/<address>.hex is the patched
// source (patch/src/...) compiled with the on-chain contract's exact compiler settings;
// it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the
// EVM Playground runs in "Patched" mode. It is etched over the EFVault implementation
// behind the ENF_ETHLEV proxy.
//
// Run: _shared/run_poc.sh 2023-08-EarningFram_exp --match-path test/EarningFram_patch.sol -vv

address constant EF_VAULT_IMPL = 0x863e572B215Fd67C855d973F870266cF827AEa5e;
IENF_ETHLEV constant VAULT = IENF_ETHLEV(0x5655c442227371267c165101048E4838a762675d);
IERC20 constant WETH_TOKEN = IERC20(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);

contract EarningFramPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x863e572b215fd67c855d973f870266cf827aea5e.hex";
    address constant ATTACKER = address(0xDeaDBeef);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 17_875_885);
        vm.label(address(VAULT), "ENF_ETHLEV");
        vm.label(EF_VAULT_IMPL, "EFVault");
    }

    function _applyPatch() internal {
        vm.etch(EF_VAULT_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original code the loop drains the strategy.
    /// The 9-iteration loop needs ~31M gas, above the fork block's 30M gas limit
    /// (the Playground gives the attack call 150M), so gas metering is paused for it.
    function test_vulnerable_exploitDrainsStrategy() public {
        uint256 assetsBefore = VAULT.totalAssets();
        vm.prank(ATTACKER);
        Exploit exploit = new Exploit();
        vm.pauseGasMetering();
        vm.prank(ATTACKER);
        exploit.exploit();
        vm.resumeGasMetering();
        uint256 profit = WETH_TOKEN.balanceOf(ATTACKER);
        emit log_named_decimal_uint("vulnerable: strategy totalAssets before", assetsBefore, 18);
        emit log_named_decimal_uint("vulnerable: strategy totalAssets after", VAULT.totalAssets(), 18);
        emit log_named_decimal_uint("vulnerable: attacker WETH profit", profit, 18);
        assertLe(VAULT.totalAssets(), 1 ether, "strategy drained");
        assertGt(profit, 250 ether, "attacker profits");
    }

    /// Patched: the same exploit reverts in its first withdraw; the strategy keeps its value.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 assetsBefore = VAULT.totalAssets();
        uint256 supplyBefore = VAULT.totalSupply();
        vm.prank(ATTACKER);
        Exploit exploit = new Exploit();
        vm.prank(ATTACKER);
        // The shares are burned before the payout, so the exploit's receive() underflows on
        // `balanceOf(this) - 1`, and the Controller's ETH push to it fails.
        vm.expectRevert(bytes("TransferHelper: ETH_TRANSFER_FAILED"));
        exploit.exploit();
        emit log_named_decimal_uint("patched: strategy totalAssets before", assetsBefore, 18);
        emit log_named_decimal_uint("patched: strategy totalAssets after", VAULT.totalAssets(), 18);
        emit log_named_decimal_uint("patched: attacker WETH", WETH_TOKEN.balanceOf(ATTACKER), 18);
        assertEq(VAULT.totalAssets(), assetsBefore, "strategy value unchanged");
        assertEq(VAULT.totalSupply(), supplyBefore, "share supply unchanged");
        assertEq(WETH_TOKEN.balanceOf(ATTACKER), 0, "no profit");
        assertEq(VAULT.balanceOf(address(exploit.exploiter())), 0, "no relocated shares");
    }

    /// Patched: an honest deposit + full withdraw still works, and burns exactly the shares.
    function test_patched_depositAndWithdrawStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        vm.deal(alice, 10 ether);

        vm.prank(alice);
        uint256 minted = VAULT.deposit{value: 10 ether}(10 ether, alice);
        assertGt(minted, 0, "shares minted");
        assertEq(VAULT.balanceOf(alice), minted);

        uint256 assets = VAULT.convertToAssets(minted);
        uint256 supplyBefore = VAULT.totalSupply();
        uint256 ethBefore = alice.balance;
        vm.prank(alice);
        uint256 burned = VAULT.withdraw(assets, alice);
        uint256 received = alice.balance - ethBefore;

        emit log_named_decimal_uint("patched: alice deposited", 10 ether, 18);
        emit log_named_decimal_uint("patched: alice withdrew (assets)", assets, 18);
        emit log_named_decimal_uint("patched: alice received ETH", received, 18);
        emit log_named_uint("patched: shares minted", minted);
        emit log_named_uint("patched: shares burned", burned);

        assertEq(VAULT.balanceOf(alice), minted - burned, "shares burned from alice");
        assertEq(VAULT.totalSupply(), supplyBefore - burned, "supply reduced by the burn");
        assertGe(burned + 1, minted, "full position burned (rounding <= 1 wei)");
        assertGt(received, 9.5 ether, "alice gets her ETH back (minus strategy fees/slippage)");
    }
}
