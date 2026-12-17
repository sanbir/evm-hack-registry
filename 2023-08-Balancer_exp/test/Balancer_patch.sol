// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "../interface.sol";
import {ContractTest as BalancerExploit} from "./Balancer_exp.sol";

// Patch verification for the Balancer boosted-pool rate manipulation (August 2023).
//
// The fix (patch/fix.diff): LinearPool gets an `_initialized` flag, set by the first swap.
// Once it is set, a swap that finds zero circulating BPT reverts with BAL#342
// (INVALID_INITIALIZATION) instead of letting LinearMath price BPT 1:1 as if the pool were
// new. This is intervention 4 of Balancer's technical post-mortem. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain contract's exact compiler settings, immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground runs
// in "Patched" mode.
//
// The attack is the unchanged DeFiHackLabs contract from test/Balancer_exp.sol (deployed here
// and driven through its own testExploit()), so both versions face the exact same calls.
//
// Run offline: _shared/run_poc.sh 2023-08-Balancer_exp --match-path test/Balancer_patch.sol -vv

interface IBBLinearPool is IERC20 {
    function getRate() external view returns (uint256);
    function getVirtualSupply() external view returns (uint256);
}

contract BalancerPatchTest is Test {
    address constant BB_A_USDC = 0x9210F1204b5a24742Eba12f710636D76240dF3d0; // patched (etched) Linear Pool
    address constant BB_A_DAI = 0x804CdB9116a10bB78768D3252355a1b18067bF8f;
    address constant BB_A_USDT = 0x2BBf681cC4eb09218BEe85EA2a5d3D13Fa40fC0C;
    bytes32 constant BB_A_USDC_POOL = 0x9210f1204b5a24742eba12f710636d76240df3d00000000000000000000000fc;
    
    IERC20 constant USDC = IERC20(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    IERC20 constant USDT = IERC20(0xdAC17F958D2ee523a2206206994597C13D831ec7);
    IERC20 constant DAI = IERC20(0x6B175474E89094C44Da98b954EedeAC495271d0F);
    IBalancerVault constant VAULT = IBalancerVault(0xBA12222222228d8Ba445958a75a0704d566BF2C8);

    string constant PATCHED_RUNTIME = "patch/runtime/0x9210f1204b5a24742eba12f710636d76240df3d0.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 18_004_651);
        vm.label(BB_A_USDC, "bb-a-USDC");
        vm.label(BB_A_DAI, "bb-a-DAI");
        vm.label(BB_A_USDT, "bb-a-USDT");
        vm.label(address(VAULT), "Balancer Vault");
    }

    function _applyPatch() internal {
        vm.etch(BB_A_USDC, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// DAI and USDT held by the Balancer Vault. The attack swaps the bb-a-DAI / bb-a-USDT it takes out of
    /// the bb-a-USD meta-pool back through their Linear Pools, so the loss lands on the Vault's DAI and
    /// USDT (the main tokens backing those legs). The sparse fork state has no getPoolTokens() slots for
    /// the meta-pool itself.
    function _vaultStables() internal view returns (uint256 dai, uint256 usdt) {
        dai = DAI.balanceOf(address(VAULT));
        usdt = USDT.balanceOf(address(VAULT));
    }

    /// Control: the unpatched Linear Pool lets the attack drain the bb-a-DAI and bb-a-USDT legs.
    function test_vulnerable_exploitDrainsMetaPool() public {
        (uint256 daiBefore, uint256 usdtBefore) = _vaultStables();
        BalancerExploit attacker = new BalancerExploit();
        attacker.testExploit();
        (uint256 daiAfter, uint256 usdtAfter) = _vaultStables();

        emit log_named_decimal_uint("vulnerable: attacker USDT", USDT.balanceOf(address(attacker)), 6);
        emit log_named_decimal_uint("vulnerable: attacker DAI", DAI.balanceOf(address(attacker)), 18);
        emit log_named_decimal_uint("vulnerable: Vault lost DAI", daiBefore - daiAfter, 18);
        emit log_named_decimal_uint("vulnerable: Vault lost USDT", usdtBefore - usdtAfter, 6);
        assertGt(USDT.balanceOf(address(attacker)), 200_000e6, "attacker walks away with USDT");
        assertGt(DAI.balanceOf(address(attacker)), 100_000e18, "attacker walks away with DAI");
        assertLt(daiAfter + 100_000e18, daiBefore, "DAI drained from the Vault");
        assertLt(usdtAfter + 200_000e6, usdtBefore, "USDT drained from the Vault");
    }

    /// The patched Linear Pool refuses the zero-supply rate reset: the same attack reverts
    /// and the Vault keeps every token.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (uint256 daiBefore, uint256 usdtBefore) = _vaultStables();
        uint256 rateBefore = IBBLinearPool(BB_A_USDC).getRate();
        BalancerExploit attacker = new BalancerExploit();

        vm.expectRevert(bytes("BAL#342"));
        attacker.testExploit();

        (uint256 daiAfter, uint256 usdtAfter) = _vaultStables();
        emit log_named_decimal_uint("patched: attacker USDT", USDT.balanceOf(address(attacker)), 6);
        emit log_named_decimal_uint("patched: attacker DAI", DAI.balanceOf(address(attacker)), 18);
        emit log_named_decimal_uint("patched: Vault DAI", daiAfter, 18);
        emit log_named_decimal_uint("patched: Vault USDT", usdtAfter, 6);
        assertEq(USDT.balanceOf(address(attacker)), 0, "no USDT stolen");
        assertEq(DAI.balanceOf(address(attacker)), 0, "no DAI stolen");
        assertEq(daiAfter, daiBefore, "Vault DAI intact");
        assertEq(usdtAfter, usdtBefore, "Vault USDT intact");
        assertEq(IBBLinearPool(BB_A_USDC).getRate(), rateBefore, "bb-a-USDC rate unchanged");
    }

    function _swap(address tokenIn, address tokenOut, uint256 amount) internal returns (uint256) {
        IERC20(tokenIn).approve(address(VAULT), type(uint256).max);
        return VAULT.swap(
            IBalancerVault.SingleSwap(BB_A_USDC_POOL, IBalancerVault.SwapKind.GIVEN_IN, tokenIn, tokenOut, amount, ""),
            IBalancerVault.FundManagement(address(this), false, payable(address(this)), false),
            0,
            block.timestamp
        );
    }

    /// The patched pool still serves honest users: joining (USDC -> bb-a-USDC) and exiting
    /// (bb-a-USDC -> USDC) work at the pool's rate, and the round trip returns the deposit.
    function test_patched_joinAndExitStillWork() public {
        _applyPatch();
        uint256 rate = IBBLinearPool(BB_A_USDC).getRate();
        uint256 supplyBefore = IBBLinearPool(BB_A_USDC).getVirtualSupply();
        deal(address(USDC), address(this), 10_000e6);
        // `_initialized` (slot 9, after BasePool's storage) is unset on the live pool; its first swap sets it.
        assertEq(uint256(vm.load(BB_A_USDC, bytes32(uint256(9)))), 0, "flag unset at the fork block");

        uint256 bptOut = _swap(address(USDC), BB_A_USDC, 10_000e6);
        assertEq(uint256(vm.load(BB_A_USDC, bytes32(uint256(9)))), 1, "first swap sets _initialized");
        emit log_named_decimal_uint("patched: rate", rate, 18);
        emit log_named_decimal_uint("patched: bb-a-USDC for 10,000 USDC", bptOut, 18);
        assertEq(IERC20(BB_A_USDC).balanceOf(address(this)), bptOut, "BPT received");
        // 10,000 USDC buys about 10,000 / rate BPT (the pool's below-target fee rebate makes it slightly more).
        assertApproxEqRel(bptOut, (10_000e18 * 1e18) / rate, 1e15, "joined at the pool rate");
        assertEq(IBBLinearPool(BB_A_USDC).getVirtualSupply(), supplyBefore + bptOut, "circulating supply grows");

        uint256 usdcOut = _swap(BB_A_USDC, address(USDC), bptOut);
        emit log_named_decimal_uint("patched: USDC back for that BPT", usdcOut, 6);
        assertApproxEqAbs(usdcOut, 10_000e6, 1, "exit returns the deposit");
        assertEq(IBBLinearPool(BB_A_USDC).getVirtualSupply(), supplyBefore, "circulating supply restored");
        assertEq(IBBLinearPool(BB_A_USDC).getRate(), rate, "rate unchanged by the round trip");
    }
}
