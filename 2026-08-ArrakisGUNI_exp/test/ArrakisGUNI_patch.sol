// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {ArrakisGUNIAttack} from "./ArrakisGUNI_exp.sol";

// Patch verification for the Arrakis V1 (G-UNI) ENS/WETH mint/burn sandwich (Aug 2026).
//
// The fix (patch/fix.diff): before mint() values the existing holdings it runs the vault's
// own _checkSlippage guard on the live slot0 price in both directions, against a 1-second
// TWAP (the price this block started at; _checkSlippage now takes the window as a
// parameter, rebalance() still passes gelatoSlippageInterval). A mint after a same-block
// swap moved spot more than gelatoSlippageBPS (sqrt-price terms) reverts with
// "high slippage". burn() is unchanged: it pays a pro-rata slice of the position and idle
// balances at any price, so holders can always exit.
//
// The patched runtime in patch/runtime/<address>.hex is the patched ArrakisVaultV1 source
// compiled with the on-chain contract's exact settings, immutables carried over; it is
// built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode. The G-UNI proxy delegatecalls into that address.
//
// Run: _shared/run_poc.sh 2026-08-ArrakisGUNI_exp --match-path test/ArrakisGUNI_patch.sol -vv

interface IArrakisVault {
    function mint(uint256 mintAmount, address receiver)
        external
        returns (uint256 amount0, uint256 amount1, uint128 liquidityMinted);
    function burn(uint256 burnAmount, address receiver)
        external
        returns (uint256 amount0, uint256 amount1, uint128 liquidityBurned);
    function getMintAmounts(uint256 amount0Max, uint256 amount1Max)
        external
        view
        returns (uint256 amount0, uint256 amount1, uint256 mintAmount);
    function totalSupply() external view returns (uint256);
    function gelatoSlippageBPS() external view returns (uint16);
    function balanceOf(address) external view returns (uint256);
}

interface IPool {
    function swap(address, bool, int256, uint160, bytes calldata) external returns (int256, int256);
    function slot0() external view returns (uint160, int24, uint16, uint16, uint16, uint8, bool);
}

contract ArrakisGUNIPatchTest is Test {
    address constant ATTACKER = 0xa3B096e4df1247794599a37Af8F5b8CB05D5EB44;
    IArrakisVault constant VAULT = IArrakisVault(0x7c687f775A3b73BBAb0E15832F24caaB5D53bDDe); // EIP-173 proxy
    address constant IMPL = 0xd68b055fb444D136e3aC4df023f4C42334F06395; // ArrakisVaultV1
    IPool constant POOL = IPool(0xb9C4a5522a2f8bA9E2fF7063Df8C02ed443337A3);
    IERC20 constant WETH = IERC20(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2); // token0
    IERC20 constant ENS = IERC20(0xC18360217D8F7Ab5e7c516566761Ea12Ce7F9D72); // token1
    uint160 constant MIN_SQRT = 4_295_128_740;
    string constant PATCHED_RUNTIME = "patch/runtime/0xd68b055fb444d136e3ac4df023f4c42334f06395.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 25_817_965);
        vm.label(address(VAULT), "ArrakisVault");
        vm.label(IMPL, "ArrakisVaultV1");
        vm.label(address(POOL), "UniV3Pool");
    }

    function _applyPatch() internal {
        vm.etch(IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's attack, deployed and run by the attacker EOA exactly as in testExploit().
    function _deployAttack() internal returns (ArrakisGUNIAttack exploit) {
        vm.prank(ATTACKER, ATTACKER);
        exploit = new ArrakisGUNIAttack();
    }

    /// Control: on the original code the same-tx mint/burn sandwich nets ~2.9414 WETH.
    function test_vulnerable_mintBurnSandwichProfits() public {
        uint256 before = WETH.balanceOf(ATTACKER);
        uint256 vaultWethBefore = WETH.balanceOf(address(VAULT));
        ArrakisGUNIAttack exploit = _deployAttack();
        exploit.attack();
        uint256 gain = WETH.balanceOf(ATTACKER) - before;
        emit log_named_decimal_uint("vulnerable: attacker WETH surplus", gain, 18);
        emit log_named_decimal_uint("vulnerable: vault idle WETH before", vaultWethBefore, 18);
        emit log_named_decimal_uint("vulnerable: vault idle WETH after", WETH.balanceOf(address(VAULT)), 18);
        assertApproxEqAbs(gain, 2_941_350_352_900_037_140, 0.02e18, "vulnerable vault should leak ~2.94 WETH");
    }

    /// Patched: the same attack reverts at mint(); the vault and the attacker are unchanged.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 attackerBefore = WETH.balanceOf(ATTACKER);
        uint256 vaultWeth = WETH.balanceOf(address(VAULT));
        uint256 vaultEns = ENS.balanceOf(address(VAULT));
        uint256 supply = VAULT.totalSupply();
        emit log_named_uint("patched: gelatoSlippageBPS (sqrt-price band)", VAULT.gelatoSlippageBPS());
        (, int24 tickBefore,,,,,) = POOL.slot0();
        emit log_named_int("patched: pool tick before the attack", tickBefore);

        ArrakisGUNIAttack exploit = _deployAttack();
        vm.expectRevert(bytes("high slippage"));
        exploit.attack();

        emit log_named_decimal_uint("patched: vault idle WETH", WETH.balanceOf(address(VAULT)), 18);
        emit log_named_decimal_uint("patched: vault idle ENS", ENS.balanceOf(address(VAULT)), 18);
        assertEq(WETH.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
        assertEq(WETH.balanceOf(address(VAULT)), vaultWeth, "vault WETH unchanged");
        assertEq(ENS.balanceOf(address(VAULT)), vaultEns, "vault ENS unchanged");
        assertEq(VAULT.totalSupply(), supply, "no shares minted");
    }

    /// Patched: at the unmanipulated price an honest deposit mints, and burning the shares
    /// returns the deposit (up to rounding).
    function test_patched_honestMintAndBurnStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        deal(address(WETH), alice, 10 ether);
        deal(address(ENS), alice, 10_000 ether);

        (uint256 want0, uint256 want1, uint256 shares) = VAULT.getMintAmounts(1 ether, 10_000 ether);
        assertGt(shares, 0, "some shares quoted");

        vm.startPrank(alice);
        WETH.approve(address(VAULT), type(uint256).max);
        ENS.approve(address(VAULT), type(uint256).max);
        (uint256 in0, uint256 in1,) = VAULT.mint(shares, alice);
        assertEq(VAULT.balanceOf(alice), shares, "shares minted");
        assertApproxEqAbs(in0, want0, 2, "WETH pulled as quoted");
        assertApproxEqAbs(in1, want1, 2, "ENS pulled as quoted");

        (uint256 out0, uint256 out1,) = VAULT.burn(shares, alice);
        vm.stopPrank();
        emit log_named_decimal_uint("honest: WETH in", in0, 18);
        emit log_named_decimal_uint("honest: WETH out", out0, 18);
        emit log_named_decimal_uint("honest: ENS in", in1, 18);
        emit log_named_decimal_uint("honest: ENS out", out1, 18);
        assertEq(VAULT.balanceOf(alice), 0, "shares burned");
        assertApproxEqRel(out0, in0, 0.0001e18, "WETH back");
        assertApproxEqRel(out1, in1, 0.0001e18, "ENS back");
    }

    /// Patched: after a large swap moves spot away from the TWAP, new mints are refused but
    /// an existing holder can still burn and exit.
    function test_patched_burnStillWorksAfterPriceMove() public {
        _applyPatch();
        address alice = makeAddr("alice");
        deal(address(WETH), alice, 10 ether);
        deal(address(ENS), alice, 10_000 ether);
        (,, uint256 shares) = VAULT.getMintAmounts(1 ether, 10_000 ether);
        vm.startPrank(alice);
        WETH.approve(address(VAULT), type(uint256).max);
        ENS.approve(address(VAULT), type(uint256).max);
        VAULT.mint(shares, alice);
        vm.stopPrank();

        // Someone dumps WETH into the pool in the same block.
        deal(address(WETH), address(this), 200 ether);
        POOL.swap(address(this), true, int256(150 ether), MIN_SQRT, "");

        vm.prank(alice);
        vm.expectRevert(bytes("high slippage"));
        VAULT.mint(shares, alice);

        vm.prank(alice);
        (uint256 out0, uint256 out1,) = VAULT.burn(shares, alice);
        emit log_named_decimal_uint("after move: WETH out", out0, 18);
        emit log_named_decimal_uint("after move: ENS out", out1, 18);
        assertEq(VAULT.balanceOf(alice), 0, "alice exited");
        assertGt(out0 + out1, 0, "alice got her slice");
    }

    function uniswapV3SwapCallback(int256 amount0Delta, int256 amount1Delta, bytes calldata) external {
        require(msg.sender == address(POOL), "not pool");
        if (amount0Delta > 0) WETH.transfer(address(POOL), uint256(amount0Delta));
        if (amount1Delta > 0) ENS.transfer(address(POOL), uint256(amount1Delta));
    }
}
