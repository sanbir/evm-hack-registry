// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "./SingularityDynaVault_exp.sol";

// Patch verification for the Singularity dynBaseUSDCv3 exploit (Base, Apr 2026).
//
// The fix (patch/fix.diff) touches the vault's two oracle contracts:
//   - UniswapV3Oracle no longer falls back to the fee-3000 pool of a pair whose fee level
//     was never configured. The attacker created exactly those token/WETH pools (empty, at
//     absurd prices) 72 blocks before the attack, which turned "no price" into "price 0".
//   - ReferenceAssetOracle reverts when neither its preferred nor any fallback oracle can
//     price a token, as its NatSpec already promises, instead of returning a value of 0.
// The patched runtimes in patch/runtime/<address>.hex are the patched sources compiled with
// the on-chain contracts' exact compiler settings, immutables carried over; they are built by
// crypto-training's scripts/build-poc-patch.mjs and are the same code the EVM Playground runs
// in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-04-SingularityDynaVault_exp --match-path test/SingularityDynaVault_patch.sol -vv

interface IDynaReferenceOracle {
    function getPrice(address base, address quote) external view returns (uint256, uint256);
    function getPrice(address base, address quote, uint256 amount) external view returns (uint256, uint256);
    function tokenReferenceValue(address token, uint256 amount) external view returns (uint256, uint256);
}

address constant UNISWAP_V3_ORACLE = 0x73B8c192bFc323C3eA224c88219d55DfC319E89f;
address constant REFERENCE_ASSET_ORACLE = 0x6Ea8e22AAfDeb8b537b59Fa857E2e49320EC5770;
address constant WETH_TOKEN = 0x4200000000000000000000000000000000000006;

contract SingularityDynaVaultPatchTest is Test {
    string constant PATCHED_UNIV3_ORACLE = "patch/runtime/0x73b8c192bfc323c3ea224c88219d55dfc319e89f.hex";
    string constant PATCHED_REF_ORACLE = "patch/runtime/0x6ea8e22aafdeb8b537b59fa857e2e49320ec5770.hex";

    uint256 constant FLASH_AMOUNT = 100_000_000_000; // 100,000 USDC, as in the PoC
    uint256 constant MIN_USDC_PROFIT = 300_000_000_000; // 300,000 USDC, as in the PoC

    IERC20 constant usdc = IERC20(USDC_TOKEN);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8548", 45_183_966);
        vm.roll(45_183_967);
        vm.warp(1_777_157_281);
        vm.label(DYNA_VAULT, "dynBaseUSDCv3");
        vm.label(UNISWAP_V3_ORACLE, "UniswapV3Oracle");
        vm.label(REFERENCE_ASSET_ORACLE, "ReferenceAssetOracle");
    }

    function _applyPatch() internal {
        vm.etch(UNISWAP_V3_ORACLE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_UNIV3_ORACLE))));
        vm.etch(REFERENCE_ASSET_ORACLE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_REF_ORACLE))));
    }

    /// The PoC's own SingularityDynaVaultAttack. CREATE2 avoids the CreateCollision the plain
    /// `new` hits at the test contract's CREATE address in this fork state.
    function _deployAttack() internal returns (SingularityDynaVaultAttack attack) {
        attack = new SingularityDynaVaultAttack{salt: bytes32(uint256(0x5d5))}(PROFIT_RECEIVER);
        vm.label(address(attack), "Attack Contract");
    }

    /// Control: the unpatched oracles let the deposit mint ~99.95% of the shares and the
    /// proportional redeem drain the reserves.
    function test_vulnerable_exploitDrainsVault() public {
        uint256 receiverBefore = usdc.balanceOf(PROFIT_RECEIVER);
        SingularityDynaVaultAttack attack = _deployAttack();

        vm.prank(ATTACKER);
        attack.execute(FLASH_AMOUNT, MIN_USDC_PROFIT);

        uint256 profit = usdc.balanceOf(PROFIT_RECEIVER) - receiverBefore;
        emit log_named_decimal_uint("vulnerable: shares minted for 100,000 USDC", attack.mintedShares(), 18);
        emit log_named_decimal_uint("vulnerable: attacker USDC profit", profit, 6);
        assertGt(attack.mintedShares(), 420_000 ether, "inflated shares");
        assertGt(profit, 413_000_000_000, "vault drained");
    }

    /// The patched oracles: the same attack reverts at the deposit and the vault keeps everything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 receiverBefore = usdc.balanceOf(PROFIT_RECEIVER);
        uint256 vaultUsdcBefore = usdc.balanceOf(DYNA_VAULT);
        uint256 vaultMetaABefore = IERC20(META_MORPHO_VAULT_A).balanceOf(DYNA_VAULT);
        uint256 vaultTokenABefore = IERC20(ZERO_LIQUIDITY_VAULT_A).balanceOf(DYNA_VAULT);
        uint256 supplyBefore = IERC20(DYNA_VAULT).totalSupply();
        SingularityDynaVaultAttack attack = _deployAttack();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("ReferenceAssetOracle: no valid reference value"));
        attack.execute(FLASH_AMOUNT, MIN_USDC_PROFIT);

        emit log_named_decimal_uint("patched: vault USDC after", usdc.balanceOf(DYNA_VAULT), 6);
        emit log_named_decimal_uint("patched: vault MetaMorpho A shares after", IERC20(META_MORPHO_VAULT_A).balanceOf(DYNA_VAULT), 18);
        emit log_named_decimal_uint("patched: vault share supply after", IERC20(DYNA_VAULT).totalSupply(), 18);
        assertEq(attack.mintedShares(), 0, "no shares minted");
        assertEq(usdc.balanceOf(PROFIT_RECEIVER), receiverBefore, "no profit");
        assertEq(usdc.balanceOf(DYNA_VAULT), vaultUsdcBefore, "vault USDC intact");
        assertEq(IERC20(META_MORPHO_VAULT_A).balanceOf(DYNA_VAULT), vaultMetaABefore, "MetaMorpho A reserve intact");
        assertEq(IERC20(ZERO_LIQUIDITY_VAULT_A).balanceOf(DYNA_VAULT), vaultTokenABefore, "redeemable token A reserve intact");
        assertEq(IERC20(DYNA_VAULT).totalSupply(), supplyBefore, "share supply unchanged");
    }

    /// Configured pools still price as before: WETH/USDC (fee 100 configured) gives the same TWAP
    /// quote through both oracles, and the reference asset is still valued 1:1.
    function test_patched_configuredPoolStillPrices() public {
        (uint256 origValue, uint256 origTs) =
            IDynaReferenceOracle(UNISWAP_V3_ORACLE).getPrice(WETH_TOKEN, USDC_TOKEN, 1 ether);
        _applyPatch();
        (uint256 value, uint256 ts) = IDynaReferenceOracle(UNISWAP_V3_ORACLE).getPrice(WETH_TOKEN, USDC_TOKEN, 1 ether);
        (uint256 refValue, uint256 refTs) =
            IDynaReferenceOracle(REFERENCE_ASSET_ORACLE).tokenReferenceValue(WETH_TOKEN, 1 ether);
        (uint256 usdcValue,) = IDynaReferenceOracle(REFERENCE_ASSET_ORACLE).tokenReferenceValue(USDC_TOKEN, 1_234_567);

        emit log_named_decimal_uint("patched: 1 WETH in USDC", value, 6);
        assertGt(value, 0, "WETH priced");
        assertGt(ts, 0, "with an observation timestamp");
        assertEq(value, origValue, "same quote as before the patch");
        assertEq(ts, origTs, "same observation");
        assertEq(refValue, value, "ReferenceAssetOracle forwards the preferred oracle's value");
        assertEq(refTs, ts);
        assertEq(usdcValue, 1_234_567, "reference asset valued 1:1");
    }

    /// The attacker-created token/WETH pools no longer produce a "valid" zero price: the
    /// preferred oracle now reports "cannot price" (timestamp 0), and with no fallback oracle
    /// able to price the token in this fork state the ReferenceAssetOracle reverts.
    function test_patched_unconfiguredPoolIgnored() public {
        (uint256 origValue, uint256 origTs) = IDynaReferenceOracle(UNISWAP_V3_ORACLE).getPrice(META_MORPHO_VAULT_C, USDC_TOKEN);
        assertEq(origValue, 0, "original: attacker pool prices the reserve at 0");
        assertGt(origTs, 0, "original: ... with a valid-looking timestamp");

        _applyPatch();
        (uint256 value, uint256 ts) = IDynaReferenceOracle(UNISWAP_V3_ORACLE).getPrice(META_MORPHO_VAULT_C, USDC_TOKEN);
        assertEq(value, 0);
        assertEq(ts, 0, "patched: unsupported, not 'worth 0'");

        vm.expectRevert(bytes("ReferenceAssetOracle: no valid reference value"));
        IDynaReferenceOracle(REFERENCE_ASSET_ORACLE).tokenReferenceValue(META_MORPHO_VAULT_C, 1 ether);
        vm.expectRevert(bytes("ReferenceAssetOracle: no valid price"));
        IDynaReferenceOracle(REFERENCE_ASSET_ORACLE).getPrice(META_MORPHO_VAULT_C, USDC_TOKEN);
    }
}
