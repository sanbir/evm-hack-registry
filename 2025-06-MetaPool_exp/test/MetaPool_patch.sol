// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {MetaPoolExploit} from "./MetaPool_exp.sol";

// Patch verification for the Meta Pool mpETH free-mint (June 2025).
//
// The fix (patch/fix.diff) is Meta Pool's own post-incident commit 32084c3
// (Meta-Pool/metapool-ethereum, contracts/Staking.sol): Staking overrides the inherited
// ERC4626 mint() so it pulls previewMint(shares) WETH from the caller and unwraps it
// before calling _deposit(), like the WETH deposit() already did. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain implementation's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
// It is etched over the Staking implementation the mpETH proxy delegates to at the fork block.
//
// Run: _shared/run_poc.sh 2025-06-MetaPool_exp --match-path test/MetaPool_patch.sol -vv

interface IStaking {
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function totalUnderlying() external view returns (uint256);
    function previewMint(uint256 shares) external view returns (uint256);
    function depositFee() external view returns (uint16);
    function treasury() external view returns (address);
    function mint(uint256 shares, address receiver) external returns (uint256);
    function depositETH(address receiver) external payable returns (uint256);
}

interface IWETH9 {
    function deposit() external payable;
    function approve(address, uint256) external returns (bool);
    function balanceOf(address) external view returns (uint256);
}

contract MetaPoolPatchTest is Test {
    IStaking constant MPETH = IStaking(0x48AFbBd342F64EF8a9Ab1C143719b63C2AD81710); // proxy
    address constant STAKING_IMPL = 0x3747484567119592fF6841df399cf679955A111A; // implementation at the fork block
    address constant POOL = 0xdF261F967E87B2aa44e18a22f4aCE5d7f74f03Cc; // LiquidUnstakePool proxy
    IWETH9 constant WETH = IWETH9(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    bytes32 constant ASSET_SLOT_VALUE = 0x000000000000000000000012c02aaa39b223fe8d0a0e5c4f27ead9083c756cc2;
    string constant PATCHED_RUNTIME = "patch/runtime/0x3747484567119592ff6841df399cf679955a111a.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 22722911 - 1);
        vm.label(address(MPETH), "mpETH Staking (proxy)");
        vm.label(STAKING_IMPL, "Staking impl");
        vm.label(POOL, "LiquidUnstakePool");
    }

    function _applyPatch() internal {
        vm.etch(STAKING_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
        // The offline fork state (anvil_state.json) only holds the slots the original exploit
        // touched. The patched mint() also reads asset(): ERC4626Upgradeable's packed
        // `_asset` (WETH) + `_decimals` (18) in slot 0x65 of the proxy. Fill it with its real
        // value at block 22,722,910 (eth_getStorageAt; same value as patch.json storageOverrides).
        vm.store(address(MPETH), bytes32(uint256(0x65)), ASSET_SLOT_VALUE);
    }

    /// The fork state already has code at this contract's first CREATE address (the original
    /// testExploit fails with CreateCollision), so deploy the PoC's exploit with CREATE2.
    function _deployExploit() internal returns (MetaPoolExploit) {
        return new MetaPoolExploit{salt: bytes32(uint256(0x4d50))}();
    }

    /// Control: on the original code the exploit mints mpETH for free and walks away with
    /// ETH and mpETH (same exploit contract and fork block as test/MetaPool_exp.sol).
    function test_vulnerable_freeMintProfit() public {
        uint256 supplyBefore = MPETH.totalSupply();
        uint256 ethBefore = address(this).balance;
        MetaPoolExploit exploit = _deployExploit();
        exploit.start();

        uint256 ethGain = address(this).balance - ethBefore;
        uint256 mpEthGain = MPETH.balanceOf(address(this));
        emit log_named_decimal_uint("vulnerable: attacker ETH gained", ethGain, 18);
        emit log_named_decimal_uint("vulnerable: attacker mpETH kept", mpEthGain, 18);
        emit log_named_decimal_uint("vulnerable: mpETH supply increase", MPETH.totalSupply() - supplyBefore, 18);
        assertGt(ethGain, 8 ether, "attacker cashes out ETH");
        assertGt(mpEthGain, 77 ether, "attacker keeps free mpETH");
    }

    /// The patched Staking: the same attack reverts in mint() and nothing changes hands.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 supplyBefore = MPETH.totalSupply();
        uint256 underlyingBefore = MPETH.totalUnderlying();
        uint256 poolEthBefore = POOL.balance;
        uint256 ethBefore = address(this).balance;

        MetaPoolExploit exploit = _deployExploit();
        vm.expectRevert(bytes("SafeERC20: low-level call failed"));
        exploit.start();

        emit log_named_decimal_uint("patched: attacker ETH gained", address(this).balance - ethBefore, 18);
        emit log_named_decimal_uint("patched: attacker mpETH", MPETH.balanceOf(address(this)), 18);
        assertEq(address(this).balance, ethBefore, "attacker gains no ETH");
        assertEq(MPETH.balanceOf(address(this)), 0, "attacker gets no mpETH");
        assertEq(MPETH.totalSupply(), supplyBefore, "no mpETH minted");
        assertEq(MPETH.totalUnderlying(), underlyingBefore, "totalUnderlying not inflated");
        assertEq(POOL.balance, poolEthBefore, "pool keeps its ETH");
    }

    /// mint() still works for an honest user who pays: it takes previewMint(shares) WETH and
    /// credits the shares (minus the protocol's deposit fee), backed by real ETH.
    function test_patched_mintPullsWethAndCreditsShares() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 shares = 10 ether;
        uint256 assets = MPETH.previewMint(shares);
        uint256 fee = (shares * MPETH.depositFee()) / 10000;
        uint256 underlyingBefore = MPETH.totalUnderlying();
        uint256 stakingAndPoolEthBefore = address(MPETH).balance + POOL.balance;

        vm.deal(alice, assets);
        vm.startPrank(alice);
        WETH.deposit{value: assets}();
        WETH.approve(address(MPETH), assets);
        uint256 paid = MPETH.mint(shares, alice);
        vm.stopPrank();

        emit log_named_decimal_uint("patched: alice paid (WETH)", paid, 18);
        emit log_named_decimal_uint("patched: alice mpETH", MPETH.balanceOf(alice), 18);
        assertEq(paid, assets, "mint returns the assets charged");
        assertEq(WETH.balanceOf(alice), 0, "alice's WETH was pulled");
        assertEq(MPETH.balanceOf(alice), shares - fee, "alice receives the shares minus the deposit fee");
        // Every credited wei arrived as real ETH in Staking or the LiquidUnstakePool.
        assertEq(address(MPETH).balance + POOL.balance, stakingAndPoolEthBefore + assets, "the ETH arrived");
        assertLe(MPETH.totalUnderlying(), underlyingBefore + assets, "totalUnderlying grows by at most what was paid");

        // depositETH is unchanged and still works.
        address bob = makeAddr("bob");
        vm.deal(bob, 1 ether);
        vm.prank(bob);
        uint256 got = MPETH.depositETH{value: 1 ether}(bob);
        assertGt(got, 0, "depositETH still mints");
    }

    receive() external payable {}
}
