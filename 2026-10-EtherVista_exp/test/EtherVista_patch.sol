// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {EtherVistaAttackRouter, IEtherVistaPair, IEtherVistaFactory, IERC20} from "./EtherVista_exp.sol";

// Patch verification for the EtherVista (Oct 2026) uint112 K-check overflow.
//
// The fix (patch/fix.diff): swap()'s invariant becomes
//     require(balance0.mul(balance1) >= uint(_reserve0).mul(_reserve1), "K");
// i.e. the uint112 reserves are widened to uint256 before multiplying (as in Uniswap V2) and
// SafeMath reverts on overflow, instead of `reserve0 * reserve1` wrapping mod 2**112.
// The patched runtime in patch/runtime/<address>.hex is the patched source compiled with the
// on-chain contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-10-EtherVista_exp --match-path test/EtherVista_patch.sol -vv

/// An honest router: prices a WETH -> VISTA swap on the constant product and calls swap().
contract HonestRouter {
    address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;

    function quote(IEtherVistaPair pair, uint256 wethIn) public view returns (uint256 vistaOut) {
        (uint112 r0, uint112 r1,) = pair.getReserves();
        vistaOut = (wethIn * uint256(r1)) / (uint256(r0) + wethIn);
    }

    function swapWethForVista(IEtherVistaPair pair, uint256 wethIn, uint256 vistaOut) external {
        IERC20(WETH).transfer(address(pair), wethIn);
        pair.swap(0, vistaOut, address(this), "");
    }
}

contract EtherVistaPatchTest is Test {
    address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address constant VISTA = 0xC9bCa88B04581699fAb5aa276CCafF7Df957cbbf;
    IEtherVistaPair constant PAIR = IEtherVistaPair(0xfdd05552F1377aA488AFed744c8024358AF02041);
    IEtherVistaFactory constant FACTORY = IEtherVistaFactory(0x9a27cb5ae0B2cEe0bb71f9A85C0D60f3920757B4);
    address constant ROUTER_SETTER = 0xCA90D843288E35beeADfCe14E5F906e3F1AFc7cB;
    string constant PATCHED_RUNTIME = "patch/runtime/0xfdd05552f1377aa488afed744c8024358af02041.hex";

    // Exact amounts from the on-chain drain tx (same as test/EtherVista_exp.sol).
    uint256 constant WETH_OUT_1 = 21_365_578_479_614_736_555;
    uint256 constant WETH_RESEED = 9_026_956_903_960_976_779;
    uint256 constant WETH_IN_2 = 4_860_669_107_788_601_981;
    uint256 constant VISTA_OUT_2 = 43_855_902_196_275_763_910_452;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 26_152_258);
        vm.warp(1_791_517_679);
        vm.roll(26_152_259);
        vm.label(address(PAIR), "EtherVistaPair");
    }

    function _applyPatch() internal {
        vm.etch(address(PAIR), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Router takeover + 1 wei VISTA seed, exactly as the PoC does before the drain.
    function _prepareAttack() internal returns (EtherVistaAttackRouter attacker) {
        attacker = new EtherVistaAttackRouter();
        vm.prank(ROUTER_SETTER);
        FACTORY.setRouter(address(attacker));
        deal(VISTA, address(attacker), 1);
    }

    function _attack(EtherVistaAttackRouter attacker) internal {
        attacker.attack(PAIR, WETH_OUT_1, WETH_RESEED, WETH_IN_2, VISTA_OUT_2);
    }

    /// Control: the unpatched pair is drained (same attack, same fork block).
    function test_vulnerable_exploitDrainsPool() public {
        EtherVistaAttackRouter attacker = _prepareAttack();
        uint256 pairWethBefore = IERC20(WETH).balanceOf(address(PAIR));
        uint256 pairVistaBefore = IERC20(VISTA).balanceOf(address(PAIR));
        _attack(attacker);
        uint256 wethProfit = IERC20(WETH).balanceOf(address(attacker));
        uint256 vistaProfit = IERC20(VISTA).balanceOf(address(attacker));
        emit log_named_decimal_uint("vulnerable: attacker WETH", wethProfit, 18);
        emit log_named_decimal_uint("vulnerable: attacker VISTA", vistaProfit, 18);
        emit log_named_decimal_uint(
            "vulnerable: pool WETH lost", pairWethBefore - IERC20(WETH).balanceOf(address(PAIR)), 18
        );
        emit log_named_decimal_uint(
            "vulnerable: pool VISTA lost", pairVistaBefore - IERC20(VISTA).balanceOf(address(PAIR)), 18
        );
        assertEq(wethProfit, 7_477_952_467_865_157_795, "WETH drained");
        assertEq(vistaProfit, VISTA_OUT_2, "VISTA drained");
    }

    /// The patched pair: the same attack reverts on the K check and the pool keeps everything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        EtherVistaAttackRouter attacker = _prepareAttack();
        (uint112 r0, uint112 r1,) = PAIR.getReserves();
        uint256 pairWethBefore = IERC20(WETH).balanceOf(address(PAIR));
        uint256 pairVistaBefore = IERC20(VISTA).balanceOf(address(PAIR));

        vm.expectRevert(bytes("K"));
        _attack(attacker);

        emit log_named_decimal_uint("patched: pool WETH after", IERC20(WETH).balanceOf(address(PAIR)), 18);
        emit log_named_decimal_uint("patched: pool VISTA after", IERC20(VISTA).balanceOf(address(PAIR)), 18);
        emit log_named_decimal_uint("patched: attacker WETH", IERC20(WETH).balanceOf(address(attacker)), 18);
        assertEq(IERC20(WETH).balanceOf(address(PAIR)), pairWethBefore, "pool WETH intact");
        assertEq(IERC20(VISTA).balanceOf(address(PAIR)), pairVistaBefore, "pool VISTA intact");
        assertEq(IERC20(WETH).balanceOf(address(attacker)), 0, "attacker got no WETH");
        assertEq(IERC20(VISTA).balanceOf(address(attacker)), 1, "attacker kept only its 1 wei seed");
        (uint112 a0, uint112 a1,) = PAIR.getReserves();
        assertEq(a0, r0, "reserve0 unchanged");
        assertEq(a1, r1, "reserve1 unchanged");
    }

    /// The patched pair still serves honest swaps priced on the real constant product,
    /// and refuses one more wei of output than the invariant allows.
    function test_patched_honestSwapStillWorks() public {
        _applyPatch();
        HonestRouter router = new HonestRouter();
        vm.prank(ROUTER_SETTER);
        FACTORY.setRouter(address(router));
        deal(WETH, address(router), 2 ether);

        (uint112 r0, uint112 r1,) = PAIR.getReserves();
        uint256 wethIn = 1 ether;
        uint256 vistaOut = router.quote(PAIR, wethIn);

        // Asking for 1 wei more than x*y=k allows is refused.
        vm.expectRevert(bytes("K"));
        router.swapWethForVista(PAIR, wethIn, vistaOut + 1);

        router.swapWethForVista(PAIR, wethIn, vistaOut);
        emit log_named_decimal_uint("patched: honest swap 1 WETH -> VISTA", vistaOut, 18);
        assertEq(IERC20(VISTA).balanceOf(address(router)), vistaOut, "router received the quoted VISTA");
        (uint112 n0, uint112 n1,) = PAIR.getReserves();
        assertEq(uint256(n0), uint256(r0) + wethIn, "reserve0 grew by the input");
        assertEq(uint256(n1), uint256(r1) - vistaOut, "reserve1 shrank by the output");
        assertGe(uint256(n0) * uint256(n1), uint256(r0) * uint256(r1), "k did not decrease");
    }
}
