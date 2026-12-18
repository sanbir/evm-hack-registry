// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {KipseliAttack, IPropAMMWrapper} from "./KipseliPropAMM_exp.sol";

// Patch verification for the Kipseli PropAMM (Apr 2026, Base) USDC-scale payout.
//
// The fix (patch/fix.diff): PropAMMWrapper.swap() first requires tokenOut == QUOTE_TOKEN
// (Base USDC), the only token the PropAMM's amountOut is denominated in. The patched runtime
// in patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain contract's exact compiler settings, immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground runs
// in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-04-KipseliPropAMM_exp --match-path test/KipseliPropAMM_patch.sol -vv

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface IWETHMin is IERC20Min {
    function deposit() external payable;
}

contract KipseliPropAMMPatchTest is Test {
    address constant ATTACKER = 0x2352a1FcA90182509dCa9c12B2CAd582a38E8b82;
    address constant WRAPPER = 0xd35C6717cCa1E04696B694DCb1643Ac3620D2152;
    address constant HOLDER = 0xBEE3211ab312a8D065c4FeF0247448e17A8da000; // the PropAMM's wallet()
    address constant WETH = 0x4200000000000000000000000000000000000006;
    address constant CBBTC = 0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf;
    address constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address constant SETTLEMENT = 0xc2Be7B94d5498b1acEb914F3a1dec4Ce502d235F; // pulls tokens out of HOLDER
    uint256 constant AMOUNT_IN = 0.04 ether;
    string constant PATCHED_RUNTIME = "patch/runtime/0xd35c6717cca1e04696b694dcb1643ac3620d2152.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8548", 45_008_654);
        vm.roll(45_008_655);
        vm.warp(1_776_806_657);
        vm.label(WRAPPER, "PropAMMWrapper");
        vm.label(HOLDER, "Kipseli cbBTC holder");
    }

    function _applyPatch() internal {
        vm.etch(WRAPPER, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _newAttack() internal returns (KipseliAttack attack) {
        // CREATE2: the fork state already has code at this test's first CREATE address
        // (the same CreateCollision makes the original testExploit fail).
        attack = new KipseliAttack{salt: keccak256("kipseli-patch")}(WRAPPER, WETH, CBBTC, ATTACKER);
        vm.deal(ATTACKER, AMOUNT_IN);
    }

    /// Control: on the original wrapper the USDC-scale amountOut is paid out as cbBTC.
    function test_vulnerable_payoutInCbBTCUnits() public {
        uint256 holderBefore = IERC20Min(CBBTC).balanceOf(HOLDER);
        uint256 attackerBefore = IERC20Min(CBBTC).balanceOf(ATTACKER);
        KipseliAttack attack = _newAttack();
        vm.prank(ATTACKER, ATTACKER);
        (uint256 quoted, uint256 received) = attack.run{value: AMOUNT_IN}();
        emit log_named_uint("vulnerable: quote (USDC units)", quoted);
        emit log_named_decimal_uint("vulnerable: cbBTC received", received, 8);
        emit log_named_decimal_uint("vulnerable: holder cbBTC lost", holderBefore - IERC20Min(CBBTC).balanceOf(HOLDER), 8);
        assertEq(received, 92_610_395, "the USDC-scale amount is paid out as cbBTC");
        assertEq(IERC20Min(CBBTC).balanceOf(ATTACKER) - attackerBefore, received);
        assertEq(holderBefore - IERC20Min(CBBTC).balanceOf(HOLDER), received);
    }

    /// The patched wrapper: the same attack reverts and no cbBTC leaves the holder.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 holderCbBTC = IERC20Min(CBBTC).balanceOf(HOLDER);
        uint256 holderWETH = IERC20Min(WETH).balanceOf(HOLDER);
        uint256 attackerCbBTC = IERC20Min(CBBTC).balanceOf(ATTACKER);
        KipseliAttack attack = _newAttack();

        vm.prank(ATTACKER, ATTACKER);
        vm.expectRevert(bytes("unsupported tokenOut"));
        attack.run{value: AMOUNT_IN}();

        emit log_named_decimal_uint("patched: holder cbBTC", IERC20Min(CBBTC).balanceOf(HOLDER), 8);
        emit log_named_decimal_uint("patched: attacker cbBTC", IERC20Min(CBBTC).balanceOf(ATTACKER), 8);
        assertEq(IERC20Min(CBBTC).balanceOf(HOLDER), holderCbBTC, "holder keeps its cbBTC");
        assertEq(IERC20Min(WETH).balanceOf(HOLDER), holderWETH, "holder WETH unchanged");
        assertEq(IERC20Min(CBBTC).balanceOf(ATTACKER), attackerCbBTC, "attacker gains no cbBTC");
        assertEq(ATTACKER.balance, AMOUNT_IN, "attacker keeps its 0.04 ETH, nothing was swapped");
    }

    /// The patched wrapper still serves the route it was built for: WETH -> USDC, paid out in
    /// USDC at the quoted amount (about 92.6 USDC for 0.04 WETH, the fair price).
    function test_patched_wethToUsdcSwapStillWorks() public {
        _applyPatch();
        // The sparse fork dump has no USDC allowance from the PropAMM wallet to its settlement
        // contract (the attack only touched cbBTC). Restore the real value at block 45,008,654:
        // USDC (FiatToken) `allowed` mapping, slot 10; read with
        // `cast storage --block 45008654 <USDC> 0xec9f...7f38` on Base.
        bytes32 slot = keccak256(abi.encode(SETTLEMENT, keccak256(abi.encode(HOLDER, uint256(10)))));
        vm.store(USDC, slot, bytes32(uint256(0xffffffffffffffffffffffffffffffffffffffffffffffffffffb093c51e28db)));
        address user = makeAddr("user");
        vm.deal(user, AMOUNT_IN);
        vm.startPrank(user);
        IWETHMin(WETH).deposit{value: AMOUNT_IN}();
        IWETHMin(WETH).approve(WRAPPER, AMOUNT_IN);
        uint256 quoted = IPropAMMWrapper(WRAPPER).quote(WETH, AMOUNT_IN, USDC);
        uint256 holderUsdcBefore = IERC20Min(USDC).balanceOf(HOLDER);
        uint256 out = IPropAMMWrapper(WRAPPER).swap(WETH, AMOUNT_IN, USDC, 1, user);
        vm.stopPrank();

        emit log_named_decimal_uint("patched: USDC quote", quoted, 6);
        emit log_named_decimal_uint("patched: USDC received", IERC20Min(USDC).balanceOf(user), 6);
        assertEq(IERC20Min(USDC).balanceOf(user), out, "user receives amountOut in USDC");
        assertEq(holderUsdcBefore - IERC20Min(USDC).balanceOf(HOLDER), out, "USDC comes from the PropAMM wallet");
        assertEq(IERC20Min(WETH).balanceOf(user), 0, "user's WETH was sold");
        // 0.04 WETH at the ~$2,316.69 WETH feed is ~$92.67: the USDC payout is a fair price.
        assertGt(out, 90e6);
        assertLt(out, 95e6);
    }
}
