// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.16;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {
    FakePool,
    InternetTokenExploit,
    ILiquidityUnifier,
    IConvertor,
    IUniswapV3Pool
} from "./InternetToken_exp.sol";

// Patch verification for the Internet Token (INT) fake-pool mint, Base 2026-09.
//
// The fix (patch/fix.diff): LiquidityUnifier._validatePoolV3Tokens also requires
// `pool` to be the Uniswap V3 factory's CREATE2 address for (token0, token1, pool.fee()),
// so swapV3 only ever stores a real factory pool in currentPoolV3. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain contract's exact compiler settings, immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-09-InternetToken_exp --match-path test/InternetToken_patch.sol -vv

interface ILiquidityUnifierView {
    function currentPoolV3() external view returns (address);
    function swapAmount() external view returns (uint256);
    function keeperFee() external view returns (uint256);
    function treasury() external view returns (address);
}

/// A fake pool that also answers fee(), with the real pool's fee tier: it passes every
/// check the patched code makes except the factory-address check.
contract FakePoolWithFee {
    address internal immutable INT;
    address internal immutable OTHER;

    constructor(address _int, address _other) {
        INT = _int;
        OTHER = _other;
    }

    function token0() external view returns (address) {
        return INT;
    }

    function token1() external view returns (address) {
        return OTHER;
    }

    function fee() external pure returns (uint24) {
        return 10000;
    }

    function swap(address, bool, int256, uint160, bytes calldata) external returns (int256, int256) {
        ILiquidityUnifier(msg.sender).uniswapV3SwapCallback(1e27, 1e27, "");
        return (0, 0);
    }
}

contract InternetTokenPatchTest is Test {
    address constant INT = 0x968D6A288d7B024D5012c0B25d67A889E4E3eC19;
    address constant OTHER = 0x1D34e08120dbD1Ea9BDBcD90C2dC919b50Ddff4C;
    address constant WETH = 0x4200000000000000000000000000000000000006;
    address constant UNIFIER_ADDR = 0x837DBAbc4f5FA78BAF177597edbDa09645822032;
    ILiquidityUnifier constant UNIFIER = ILiquidityUnifier(UNIFIER_ADDR);
    IConvertor constant CONVERTOR = IConvertor(0x6b82fDFC0344Bd76d5Cb58BC24D0FfE947975516);
    IUniswapV3Pool constant REAL_POOL = IUniswapV3Pool(0xDEc6EadbD8eD3F655CBA4Bb4eeFF6fB43B16969d);

    // Same attacker-chosen amounts as test/InternetToken_exp.sol.
    uint256 constant MINT_AMOUNT = 0x02fd7b8b9b6ae2957e395f97; // 925,411,678.379023085745037207 INT
    uint256 constant DUMP_AMOUNT = 0x856566164204289e81c00a; //  161,265,976.195260022578593802 INT

    uint256 constant FLOAT_BASE = 1e10; // Constants.FLOAT_BASE
    uint256 constant SWAP_AMOUNT_SLOT = 2; // LiquidityUnifier.swapAmount (slot 0 is ReentrancyGuard._status)

    string constant PATCHED_RUNTIME = "patch/runtime/0x837dbabc4f5fa78baf177597edbda09645822032.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8548", 51_593_877); // same block as the PoC
        vm.label(UNIFIER_ADDR, "LiquidityUnifier");
        vm.label(INT, "INT");
        vm.label(address(REAL_POOL), "INT/WETH pool");
    }

    function _applyPatch() internal {
        vm.etch(UNIFIER_ADDR, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _attack(address recipient) internal {
        new InternetTokenExploit(
            INT, OTHER, WETH, UNIFIER, CONVERTOR, REAL_POOL, recipient, MINT_AMOUNT, DUMP_AMOUNT
        );
    }

    /// Control: on the original code the attack mints 925.4M INT and takes 5.85 WETH.
    function test_vulnerable_exploitMintsIntAndTakesWeth() public {
        address recipient = makeAddr("recipient");
        uint256 supplyBefore = IERC20(INT).totalSupply();
        uint256 poolWethBefore = IERC20(WETH).balanceOf(address(REAL_POOL));

        _attack(recipient);

        uint256 wethGained = IERC20(WETH).balanceOf(recipient);
        emit log_named_decimal_uint("vulnerable: WETH taken", wethGained, 18);
        emit log_named_decimal_uint("vulnerable: INT kept", IERC20(INT).balanceOf(recipient), 18);
        emit log_named_decimal_uint("vulnerable: INT supply increase", IERC20(INT).totalSupply() - supplyBefore, 18);
        assertEq(wethGained, 5_846_988_019_325_688_317, "WETH taken from the real pool");
        assertEq(IERC20(INT).balanceOf(recipient), MINT_AMOUNT - DUMP_AMOUNT, "INT kept");
        assertEq(IERC20(INT).totalSupply(), supplyBefore + MINT_AMOUNT, "INT minted from nothing");
        assertEq(IERC20(WETH).balanceOf(address(REAL_POOL)), poolWethBefore - wethGained, "pool lost the WETH");
    }

    /// The patched code: the same attack reverts in swapV3's pool check; nothing is minted or taken.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        address recipient = makeAddr("recipient");
        uint256 supplyBefore = IERC20(INT).totalSupply();
        uint256 poolWethBefore = IERC20(WETH).balanceOf(address(REAL_POOL));
        uint256 poolIntBefore = IERC20(INT).balanceOf(address(REAL_POOL));

        // FakePool has no fee(), so the new factory-address check reverts with empty data.
        vm.expectRevert(bytes(""));
        this.attackExternal(recipient);

        emit log_named_decimal_uint("patched: INT supply", IERC20(INT).totalSupply(), 18);
        emit log_named_decimal_uint("patched: pool WETH", IERC20(WETH).balanceOf(address(REAL_POOL)), 18);
        assertEq(IERC20(INT).totalSupply(), supplyBefore, "no INT minted");
        assertEq(IERC20(WETH).balanceOf(address(REAL_POOL)), poolWethBefore, "pool keeps its WETH");
        assertEq(IERC20(INT).balanceOf(address(REAL_POOL)), poolIntBefore, "pool INT unchanged");
        assertEq(IERC20(WETH).balanceOf(recipient), 0, "attacker gets no WETH");
        assertEq(IERC20(INT).balanceOf(recipient), 0, "attacker gets no INT");
        assertEq(ILiquidityUnifierView(UNIFIER_ADDR).currentPoolV3(), address(0), "currentPoolV3 untouched");
    }

    function attackExternal(address recipient) external {
        _attack(recipient);
    }

    /// A fake pool that does implement fee() still fails: it is not at the factory's address.
    function test_patched_fakePoolWithFeeRejected() public {
        _applyPatch();
        FakePoolWithFee fake = new FakePoolWithFee(INT, OTHER);
        uint256 supplyBefore = IERC20(INT).totalSupply();

        vm.expectRevert(bytes("invalid pool"));
        UNIFIER.swapV3(OTHER, address(fake));

        assertEq(IERC20(INT).totalSupply(), supplyBefore, "no INT minted");
        assertEq(IERC20(INT).balanceOf(address(fake)), 0, "fake pool got nothing");
    }

    /// The patch keeps the keeper job working on the real Uniswap V3 INT/WETH pool:
    /// INT is minted into the pool, swapped for WETH, the keeper and treasury are paid,
    /// and INT supply does not increase.
    function test_patched_realPoolKeeperSwapStillWorks() public {
        _applyPatch();
        // Smaller keeper swap than the configured 1e9 INT, inside the liquidity range the
        // PoC's own dump touched (the offline state holds only those ticks).
        assertEq(uint256(vm.load(UNIFIER_ADDR, bytes32(SWAP_AMOUNT_SLOT))), 1e27, "swapAmount slot");
        vm.store(UNIFIER_ADDR, bytes32(SWAP_AMOUNT_SLOT), bytes32(uint256(1_000_000e18)));
        assertEq(ILiquidityUnifierView(UNIFIER_ADDR).swapAmount(), 1_000_000e18);

        address keeper = makeAddr("keeper");
        address treasury = ILiquidityUnifierView(UNIFIER_ADDR).treasury();
        uint256 keeperFee = ILiquidityUnifierView(UNIFIER_ADDR).keeperFee();
        uint256 supplyBefore = IERC20(INT).totalSupply();
        uint256 treasuryBefore = IERC20(WETH).balanceOf(treasury);
        uint256 poolWethBefore = IERC20(WETH).balanceOf(address(REAL_POOL));

        vm.prank(keeper);
        UNIFIER.swapV3(WETH, address(REAL_POOL));

        uint256 keeperGot = IERC20(WETH).balanceOf(keeper);
        uint256 treasuryGot = IERC20(WETH).balanceOf(treasury) - treasuryBefore;
        uint256 received = poolWethBefore - IERC20(WETH).balanceOf(address(REAL_POOL));
        emit log_named_decimal_uint("patched keeper swap: WETH out of pool", received, 18);
        emit log_named_decimal_uint("patched keeper swap: keeper fee", keeperGot, 18);
        emit log_named_decimal_uint("patched keeper swap: treasury", treasuryGot, 18);
        assertGt(received, 0, "real pool swap executed");
        assertEq(keeperGot, received * keeperFee / FLOAT_BASE, "keeper paid its fee");
        assertEq(keeperGot + treasuryGot, received, "all WETH distributed");
        assertLe(IERC20(INT).totalSupply(), supplyBefore, "INT supply did not increase");
        assertEq(ILiquidityUnifierView(UNIFIER_ADDR).currentPoolV3(), address(0), "currentPoolV3 cleared");
    }
}
