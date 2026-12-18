// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
// The Playground's exploit contract (same flash loan, same swaps, same swapToWETH call as
// test/DRLVaultV3_exp.sol, without cheatcodes), so the same attack runs against both versions.
import {DRLVaultV3 as DRLVaultV3Attacker} from "./2025-11-DRLVaultV3.sol";

// Patch verification for the DRLVaultV3 (Nov 2025) self-referential slippage exploit.
//
// The fix (patch/fix.diff): getQuoteForUSDC() and getQuoteForWETH(), the QuoterV2 quotes every
// swap derives its amountOutMinimum from, first call _checkTwap(). It reads the USDC/WETH pool's
// 10-minute TWAP tick with observe() and reverts with "Price deviates from TWAP" when the spot tick
// is more than slippageBps (50 = 0.5% = 50 ticks) away from it. The patched runtime in
// patch/runtime/<address>.hex is the patched source compiled with the on-chain contract's exact
// compiler settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode. It is etched over the DRLVaultV3 implementation
// that the victim clone (0x6A06...) delegatecalls into.
//
// Run: _shared/run_poc.sh 2025-11-DRLVaultV3_exp --match-path test/DRLVaultV3_patch.sol -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
}

interface IVault {
    function swapToWETH(uint256 _amount) external returns (uint256 _amountOut);
    function getQuoteForUSDC(uint24 _fee, uint256 _amountIn) external returns (uint256);
    function getQuoteForWETH(uint24 _fee, uint256 _amountIn) external returns (uint256);
}

address constant VAULT = 0x6A06707ab339BEE00C6663db17DdB422301ff5e8; // clone (victim)
address constant VAULT_IMPL = 0x8aA6B0E10BD6DBaf5159967F92f2E740afE2b4C3; // DRLVaultV3 implementation
address constant POOL = 0xE0554a476A092703abdB3Ef35c80e0D76d32939F; // USDC/WETH 0.01% Uniswap V3
IERC20Like constant USDC = IERC20Like(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
IERC20Like constant WETH = IERC20Like(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);

contract DRLVaultV3PatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x8aa6b0e10bd6dbaf5159967f92f2e740afe2b4c3.hex";
    uint256 constant VAULT_USDC = 100_000e6;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 23769387 - 1);
        vm.label(VAULT, "DRLVaultV3 (clone)");
        vm.label(VAULT_IMPL, "DRLVaultV3 (implementation)");
        vm.label(POOL, "USDC/WETH pool");
    }

    function _applyPatch() internal {
        vm.etch(VAULT_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
        _loadObservations();
    }

    /// The sparse fork state holds only observations[57] and [58] of the pool's 76-slot oracle
    /// ring (slots 0x41, 0x42): the vulnerable code never calls observe(). These are the real
    /// values of the ring slots observe([600, 0]) reads at the fork block, from an Ethereum
    /// archive node (`cast storage 0xE0554a476A092703abdB3Ef35c80e0D76d32939F <slot> --block 23769386`).
    /// All slots except 0x1b, 0x24 and 0x2e are the attack run's reads (the same values as
    /// patch.json storageOverrides); 0x1b, 0x24 and 0x2e are read only by the honest calls below.
    function _loadObservations() internal {
        vm.store(POOL, bytes32(uint256(0x1b)), bytes32(uint256(0x01002a700a000033875194ead46816d3770985cebb0016bf67ff815c6911efa3)));
        vm.store(POOL, bytes32(uint256(0x1c)), bytes32(uint256(0x01002a700a000033875194ee6a67713850fb3e40930016bf6823197c6911efaf)));
        vm.store(POOL, bytes32(uint256(0x1d)), bytes32(uint256(0x01002a700a000033875194f20066cb9d2aecf6b26b0016bf6846b1a86911efbb)));
        vm.store(POOL, bytes32(uint256(0x24)), bytes32(uint256(0x01002a700a000033875195242c9ce5ca0fe697b1d10016bf6a3903146911f063)));
        vm.store(POOL, bytes32(uint256(0x25)), bytes32(uint256(0x01002a700a00003387519532849a4f5d77ad7979340016bf6ac763c46911f093)));
        vm.store(POOL, bytes32(uint256(0x26)), bytes32(uint256(0x01002a700a000033875195361a99a9c2519f31eb0c0016bf6aeafc506911f09f)));
        vm.store(POOL, bytes32(uint256(0x27)), bytes32(uint256(0x01002a700a00003387519539b09904272b90ea5ce40016bf6b0e95006911f0ab)));
        vm.store(POOL, bytes32(uint256(0x28)), bytes32(uint256(0x01002a700a0000338751953d46985e8c0582a2cebc0016bf6b322e106911f0b7)));
        vm.store(POOL, bytes32(uint256(0x29)), bytes32(uint256(0x01002a700a0000338751954808966dba9357cc24460016bf6b9cf9646911f0db)));
        vm.store(POOL, bytes32(uint256(0x2a)), bytes32(uint256(0x01002a700a0000338751954b9e95c81f6d4984961e0016bf6bc092d46911f0e7)));
        vm.store(POOL, bytes32(uint256(0x2b)), bytes32(uint256(0x01002a700a0000338751954f34952284473b3d07f60016bf6be42c746911f0f3)));
        vm.store(POOL, bytes32(uint256(0x2e)), bytes32(uint256(0x01002a700a00003387519564b89140e162e58fb3090016bf6cb9c6406911f13b)));
        vm.store(POOL, bytes32(uint256(0x2f)), bytes32(uint256(0x01002a700a0000338751956be48ff5ab16c90096ba0016bf6d00f9f86911f153)));
        vm.store(POOL, bytes32(uint256(0x30)), bytes32(uint256(0x01002a700a00003387519573108eaa74caac717a6b0016bf6d482d206911f16b)));
        vm.store(POOL, bytes32(uint256(0x43)), bytes32(uint256(0x01002a700a000033875193e8dcccc3ad185277b1920016bf5dfcbcc46911ec43)));
    }

    /// Control: on the original code the vault sells its 100,000 USDC for dust and the
    /// attacker keeps ~27 WETH.
    function test_vulnerable_vaultDrained() public {
        assertEq(USDC.balanceOf(VAULT), VAULT_USDC, "vault starts with 100,000 USDC");
        DRLVaultV3Attacker attacker = new DRLVaultV3Attacker();
        attacker.testExploit();
        emit log_named_decimal_uint("vulnerable: vault USDC after", USDC.balanceOf(VAULT), 6);
        emit log_named_decimal_uint("vulnerable: vault WETH after", WETH.balanceOf(VAULT), 18);
        emit log_named_decimal_uint("vulnerable: attacker WETH profit", WETH.balanceOf(address(attacker)), 18);
        assertEq(USDC.balanceOf(VAULT), 0, "vault's USDC is gone");
        assertLt(WETH.balanceOf(VAULT), 0.001 ether, "vault got dust for it");
        assertGt(WETH.balanceOf(address(attacker)), 27 ether, "attacker profits ~27 WETH");
    }

    /// Patched: the same attack reverts at the vault's quote, so the flash loan unwinds and
    /// the vault keeps its 100,000 USDC.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        DRLVaultV3Attacker attacker = new DRLVaultV3Attacker();
        vm.expectRevert(bytes("Price deviates from TWAP"));
        attacker.testExploit();
        emit log_named_decimal_uint("patched: vault USDC after", USDC.balanceOf(VAULT), 6);
        emit log_named_decimal_uint("patched: attacker WETH", WETH.balanceOf(address(attacker)), 18);
        assertEq(USDC.balanceOf(VAULT), VAULT_USDC, "vault keeps its 100,000 USDC");
        assertEq(WETH.balanceOf(VAULT), 0, "vault sold nothing");
        assertEq(WETH.balanceOf(address(attacker)), 0, "attacker gains nothing");
    }

    /// Patched: at an honest price (spot within 50 ticks of the TWAP) quotes and swaps still work,
    /// at the market rate.
    function test_patched_swapAtHonestPriceStillWorks() public {
        _applyPatch();
        uint256 quoteUsdc = IVault(VAULT).getQuoteForUSDC(100, 10_000e6);
        uint256 quoteWeth = IVault(VAULT).getQuoteForWETH(100, 1 ether);
        emit log_named_decimal_uint("patched: quote 10,000 USDC -> WETH", quoteUsdc, 18);
        emit log_named_decimal_uint("patched: quote 1 WETH -> USDC", quoteWeth, 6);
        assertGt(quoteWeth, 3_000e6, "1 WETH quotes at the market price");
        assertLt(quoteWeth, 4_000e6, "1 WETH quotes at the market price");

        uint256 out = IVault(VAULT).swapToWETH(10_000e6);
        emit log_named_decimal_uint("patched: swapToWETH(10,000 USDC) received WETH", out, 18);
        assertEq(USDC.balanceOf(VAULT), VAULT_USDC - 10_000e6, "USDC sold");
        assertEq(WETH.balanceOf(VAULT), out, "WETH received by the vault");
        assertGe(out, quoteUsdc * 9950 / 10000, "received at least the slippage-bounded quote");
    }
}
