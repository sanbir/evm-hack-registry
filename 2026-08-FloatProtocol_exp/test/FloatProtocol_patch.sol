// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {FloatHypervisorAttack} from "./FloatProtocol_exp.sol";

// Patch verification for the Float Protocol Hypervisor (Aug 2026) spot-price deposit sandwich.
//
// The fix (patch/fix.diff): Hypervisor.deposit() calls _checkPriceChange() before it prices
// the deposit. It reverts with "Price change Overflow" when the pool's current tick is more
// than 200 ticks (~2%) away from the pool's 1-hour TWAP, so shares can no longer be minted at
// a slot0 price the depositor moved inside the same transaction. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/contracts/Hypervisor.sol)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-08-FloatProtocol_exp -vv

interface IDepositProxyP {
    function deposit(uint256 deposit0, uint256 deposit1, address to) external returns (uint256 shares);
}

interface IHypervisorP {
    function withdraw(uint256 shares, address to, address from) external returns (uint256 amount0, uint256 amount1);
    function getTotalAmounts() external view returns (uint256 total0, uint256 total1);
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
}

interface IPoolP {
    function swap(address recipient, bool zeroForOne, int256 amountSpecified, uint160 sqrtPriceLimitX96, bytes calldata data)
        external
        returns (int256 amount0, int256 amount1);
    function slot0() external view returns (uint160, int24, uint16, uint16, uint16, uint8, bool);
}

/// A user who moves the pool price with an ordinary swap and then deposits (no flash loan).
contract SwapThenDeposit {
    IPoolP constant POOL = IPoolP(0xE8c2030686fC3b0161Ee1def0E8d01dFe4FAc0Ac);
    IERC20 constant TOKEN0 = IERC20(0xb05097849BCA421A3f51B249BA6CCa4aF4b97cb9);
    IERC20 constant WETH = IERC20(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);

    function run(int256 dump0, address proxy, uint256 d0, uint256 d1) external returns (uint256) {
        TOKEN0.approve(proxy, type(uint256).max);
        WETH.approve(proxy, type(uint256).max);
        POOL.swap(address(this), true, dump0, 4_295_128_740, "");
        return IDepositProxyP(proxy).deposit(d0, d1, address(this));
    }

    function uniswapV3SwapCallback(int256 a0, int256 a1, bytes calldata) external {
        if (a0 > 0) TOKEN0.transfer(address(POOL), uint256(a0));
        if (a1 > 0) WETH.transfer(address(POOL), uint256(a1));
    }
}

contract FloatProtocolPatchTest is Test {
    address constant ATTACKER = 0xAEA29218262dc6b0904Ca077f6527C49dfd426D9;
    address constant HYPER_A = 0x85CBeD523459b7f6F81C11e710DF969703a8A70C;
    address constant HYPER_B = 0xc86B1e7FA86834CaC1468937cdd53ba3cCbC1153;
    address constant UNIPROXY_A = 0x3803729416AA5207FE801C1C565B906F6f3f8a28;
    IPoolP constant POOL = IPoolP(0xE8c2030686fC3b0161Ee1def0E8d01dFe4FAc0Ac);
    IERC20 constant TOKEN0 = IERC20(0xb05097849BCA421A3f51B249BA6CCa4aF4b97cb9);
    IERC20 constant WETH = IERC20(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    string constant PATCHED_RUNTIME = "patch/runtime/0x85cbed523459b7f6f81c11e710df969703a8a70c.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 25_874_401);
        vm.label(HYPER_A, "HypervisorA");
        vm.label(HYPER_B, "HypervisorB");
        vm.label(UNIPROXY_A, "DepositProxyA");
        vm.label(address(POOL), "UniV3Pool");
    }

    function _applyPatch() internal {
        vm.etch(HYPER_A, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _deployExploit() internal returns (FloatHypervisorAttack exploit) {
        vm.prank(ATTACKER, ATTACKER);
        exploit = new FloatHypervisorAttack();
    }

    function _vault(address h) internal view returns (uint256 t0, uint256 t1, uint256 supply) {
        (t0, t1) = IHypervisorP(h).getTotalAmounts();
        supply = IHypervisorP(h).totalSupply();
    }

    /// Control: the unpatched Hypervisors are drained (same attack, same fork block).
    function test_vulnerable_attackerProfits() public {
        (uint256 a0, uint256 a1,) = _vault(HYPER_A);
        (uint256 b0, uint256 b1,) = _vault(HYPER_B);
        uint256 before = ATTACKER.balance;
        FloatHypervisorAttack exploit = _deployExploit();
        exploit.attack();
        uint256 gain = ATTACKER.balance - before;
        (uint256 a0x, uint256 a1x,) = _vault(HYPER_A);
        (uint256 b0x, uint256 b1x,) = _vault(HYPER_B);
        emit log_named_decimal_uint("vulnerable: attacker ETH profit", gain, 18);
        emit log_named_decimal_uint("vulnerable: Hypervisor A token0 before", a0, 18);
        emit log_named_decimal_uint("vulnerable: Hypervisor A token0 after ", a0x, 18);
        emit log_named_decimal_uint("vulnerable: Hypervisor A WETH before  ", a1, 18);
        emit log_named_decimal_uint("vulnerable: Hypervisor A WETH after   ", a1x, 18);
        emit log_named_decimal_uint("vulnerable: Hypervisor B token0 before", b0, 18);
        emit log_named_decimal_uint("vulnerable: Hypervisor B token0 after ", b0x, 18);
        emit log_named_decimal_uint("vulnerable: Hypervisor B WETH before  ", b1, 18);
        emit log_named_decimal_uint("vulnerable: Hypervisor B WETH after   ", b1x, 18);
        assertApproxEqAbs(gain, 10.7066e18, 0.05e18, "vulnerable run should pay the attacker ~10.7066 ETH");
    }

    /// The patched Hypervisor: the same attack reverts at its first deposit, nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (uint256 a0, uint256 a1, uint256 aS) = _vault(HYPER_A);
        (uint256 b0, uint256 b1, uint256 bS) = _vault(HYPER_B);
        uint256 before = ATTACKER.balance;
        FloatHypervisorAttack exploit = _deployExploit();

        vm.expectRevert(bytes("Price change Overflow"));
        exploit.attack();

        assertEq(ATTACKER.balance, before, "attacker gains nothing");
        (uint256 a0x, uint256 a1x, uint256 aSx) = _vault(HYPER_A);
        (uint256 b0x, uint256 b1x, uint256 bSx) = _vault(HYPER_B);
        assertEq(a0x, a0, "Hypervisor A token0 intact");
        assertEq(a1x, a1, "Hypervisor A WETH intact");
        assertEq(aSx, aS, "Hypervisor A supply unchanged");
        assertEq(b0x, b0, "Hypervisor B token0 intact");
        assertEq(b1x, b1, "Hypervisor B WETH intact");
        assertEq(bSx, bS, "Hypervisor B supply unchanged");
        emit log_named_decimal_uint("patched: attacker ETH profit", ATTACKER.balance - before, 18);
        emit log_named_decimal_uint("patched: Hypervisor A WETH", a1x, 18);
        emit log_named_decimal_uint("patched: Hypervisor B WETH", b1x, 18);
    }

    /// An honest deposit at an unmanipulated price still works, and the shares redeem for
    /// what was put in (minus rounding).
    function test_patched_honestDepositAndWithdraw() public {
        _applyPatch();
        address alice = makeAddr("alice");
        (uint256 t0, uint256 t1,) = _vault(HYPER_A);
        uint256 d0 = 1000e18;
        uint256 d1 = d0 * t1 / t0; // the vault's own ratio
        deal(address(TOKEN0), alice, d0);
        deal(address(WETH), alice, d1);

        vm.startPrank(alice);
        TOKEN0.approve(UNIPROXY_A, d0);
        WETH.approve(UNIPROXY_A, d1);
        uint256 shares = IDepositProxyP(UNIPROXY_A).deposit(d0, d1, alice);
        assertGt(shares, 0, "shares minted");
        assertEq(IHypervisorP(HYPER_A).balanceOf(alice), shares, "alice holds the shares");

        (uint256 out0, uint256 out1) = IHypervisorP(HYPER_A).withdraw(shares, alice, alice);
        vm.stopPrank();
        emit log_named_decimal_uint("patched: alice shares", shares, 18);
        emit log_named_decimal_uint("patched: alice token0 in/out", out0, 18);
        emit log_named_decimal_uint("patched: alice WETH in", d1, 18);
        emit log_named_decimal_uint("patched: alice WETH out", out1, 18);
        assertApproxEqRel(out0, d0, 0.001e18, "token0 back");
        assertApproxEqRel(out1, d1, 0.001e18, "WETH back");
    }

    /// The guard is a price band, not a kill switch: a small swap (<2%) before a deposit is
    /// accepted, the attack's large dump is not.
    function test_patched_depositGuardedByTwapBand() public {
        _applyPatch();
        (uint256 t0, uint256 t1,) = _vault(HYPER_A);
        uint256 d0 = 1000e18;
        uint256 d1 = d0 * t1 / t0;

        SwapThenDeposit small = new SwapThenDeposit();
        deal(address(TOKEN0), address(small), 2000e18);
        deal(address(WETH), address(small), d1 * 2);
        uint256 shares = small.run(500e18, UNIPROXY_A, d0, d1);
        (, int24 tickSmall,,,,,) = POOL.slot0();
        emit log_named_int("patched: tick after small swap", tickSmall);
        assertGt(shares, 0, "deposit after a small price move works");

        SwapThenDeposit big = new SwapThenDeposit();
        deal(address(TOKEN0), address(big), 200_000e18);
        deal(address(WETH), address(big), d1 * 2);
        vm.expectRevert(bytes("Price change Overflow"));
        big.run(114_000e18, UNIPROXY_A, d0, d1);
    }
}
