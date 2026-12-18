// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {InfinitySixDrain, InfinitySixReferralHelper, IERC20, IInfinitySix} from "./2026-03-InfinitySix.sol";

// Patch verification for the InfinitySix (BSC, Mar 2026) stale-TWAP over-payout.
//
// The fix (patch/fix.diff): withdraw() prices the USDT-denominated payout at the higher of
// the TWAP and the pool's current spot price (new internal view _settlementPrice()), instead
// of the TWAP alone. The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/blackpanthercontract.sol) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code
// the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-03-InfinitySix_exp --match-path test/InfinitySix_patch.sol -vv

interface IPair {
    function getReserves() external view returns (uint112, uint112, uint32);
    function token0() external view returns (address);
}

contract InfinitySixPatchTest is Test {
    address constant INFINITY = 0x1cb36b0F1eFd9b738997DA3d5525364c7e82A18a;
    address constant USDT = 0x55d398326f99059fF775485246999027B3197955;
    address constant I6 = 0xd7684971AfE4C231fa9aF6B53e18eAF86438A0e6;
    address constant PAIR = 0xDC769F4d941408ab5C12db981E50ED3E69357E36;
    address constant ROUTER = 0x10ED43C718714eb63d5aA57B78B54704E256024E;
    address constant GENESIS = 0xf86c0c3883878a55F6CF82C9daABC2E59ab6dcE3;

    uint256 constant SPONSOR_INVEST = 885_815.60 ether;
    uint256 constant REFERRAL_INVEST = 124_014_184.40 ether;
    uint256 constant CAPITAL = SPONSOR_INVEST + REFERRAL_INVEST + 1 ether;

    string constant PATCHED_RUNTIME = "patch/runtime/0x1cb36b0f1efd9b738997da3d5525364c7e82a18a.hex";

    event Withdrawn(address indexed user, uint256 usdtValue, uint256 tokenAmount);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 89_703_285);
        vm.label(INFINITY, "InfinitySix");
        vm.label(USDT, "USDT");
        vm.label(I6, "i6");
        vm.label(PAIR, "i6/USDT pair");
    }

    function _applyPatch() internal {
        vm.etch(INFINITY, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _deployDrain() internal returns (InfinitySixDrain drain) {
        drain = new InfinitySixDrain();
        deal(USDT, address(drain), CAPITAL);
    }

    function _spotPrice() internal view returns (uint256) {
        (uint112 r0, uint112 r1,) = IPair(PAIR).getReserves();
        return IPair(PAIR).token0() == I6 ? (uint256(r1) * 1e18) / r0 : (uint256(r0) * 1e18) / r1;
    }

    /// Control: the unpatched contract pays ~5.6M i6 at the stale TWAP and the attack profits.
    function test_vulnerable_exploitProfits() public {
        uint256 reserveBefore = IERC20(I6).balanceOf(INFINITY);
        InfinitySixDrain drain = _deployDrain();
        drain.run();
        uint256 usdtAfter = IERC20(USDT).balanceOf(address(drain));
        emit log_named_decimal_uint("vulnerable: i6 reserve before", reserveBefore, 18);
        emit log_named_decimal_uint("vulnerable: i6 reserve after", IERC20(I6).balanceOf(INFINITY), 18);
        emit log_named_decimal_uint("vulnerable: net USDT profit", usdtAfter - CAPITAL, 18);
        assertGt(usdtAfter, CAPITAL + 100_000 ether, "vulnerable InfinitySix should be exploitable");
    }

    /// The patched contract: the same exploit contract and calls revert (the PoC's own
    /// over-mint check fails) and the i6 reserve and the attacker's USDT are untouched.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 reserveBefore = IERC20(I6).balanceOf(INFINITY);
        uint256 pairUsdtBefore = IERC20(USDT).balanceOf(PAIR);
        InfinitySixDrain drain = _deployDrain();

        vm.expectRevert(bytes("expected multi-million i6 over-mint"));
        drain.run();

        assertEq(IERC20(I6).balanceOf(INFINITY), reserveBefore, "i6 reserve untouched");
        assertEq(IERC20(USDT).balanceOf(PAIR), pairUsdtBefore, "pool USDT untouched");
        assertEq(IERC20(USDT).balanceOf(address(drain)), CAPITAL, "no profit");
    }

    /// Same attack steps without the PoC's over-mint check: withdraw() now pays only a few
    /// hundred i6 (priced at the pumped spot), and dumping them cannot recover the capital.
    function test_patched_attackWithoutGuardLoses() public {
        _applyPatch();
        uint256 reserveBefore = IERC20(I6).balanceOf(INFINITY);
        deal(USDT, address(this), CAPITAL);

        IERC20(USDT).approve(INFINITY, type(uint256).max);
        IInfinitySix(INFINITY).invest(SPONSOR_INVEST, GENESIS, 0);
        InfinitySixReferralHelper helper = new InfinitySixReferralHelper();
        require(IERC20(USDT).transfer(address(helper), REFERRAL_INVEST), "fund helper");
        helper.invest(INFINITY, USDT, address(this), REFERRAL_INVEST);

        uint256 twap = IInfinitySix(INFINITY).twapPrice();
        uint256 spot = _spotPrice();
        IInfinitySix(INFINITY).withdraw();
        uint256 i6Got = IERC20(I6).balanceOf(address(this));

        IERC20(I6).approve(ROUTER, type(uint256).max);
        address[] memory path = new address[](2);
        path[0] = I6;
        path[1] = USDT;
        (bool ok,) = ROUTER.call(
            abi.encodeWithSignature(
                "swapExactTokensForTokensSupportingFeeOnTransferTokens(uint256,uint256,address[],address,uint256)",
                i6Got, 0, path, address(this), block.timestamp
            )
        );
        require(ok, "dump failed");
        uint256 usdtAfter = IERC20(USDT).balanceOf(address(this));

        emit log_named_decimal_uint("patched: TWAP (stale)", twap, 18);
        emit log_named_decimal_uint("patched: spot at withdraw", spot, 18);
        emit log_named_decimal_uint("patched: i6 received from withdraw", i6Got, 18);
        emit log_named_decimal_uint("patched: i6 reserve after", IERC20(I6).balanceOf(INFINITY), 18);
        emit log_named_decimal_uint("patched: USDT after dump", usdtAfter, 18);
        emit log_named_decimal_uint("patched: attacker loss", CAPITAL - usdtAfter, 18);

        assertLt(i6Got, 1_000 ether, "payout priced at the live pool price");
        assertGt(IERC20(I6).balanceOf(INFINITY), reserveBefore, "reserve not drained");
        assertLt(usdtAfter, CAPITAL, "attack loses money");
    }

    /// An honest investor still withdraws: after two days the 0.5%/day reward is paid in i6 at
    /// max(TWAP, spot), with the contract's usual 5% burn.
    function test_patched_honestWithdrawStillPays() public {
        _applyPatch();
        address alice = makeAddr("alice");
        deal(USDT, alice, 1_000 ether);
        vm.startPrank(alice);
        IERC20(USDT).approve(INFINITY, type(uint256).max);
        IInfinitySix(INFINITY).invest(1_000 ether, GENESIS, 0);
        vm.stopPrank();

        vm.warp(block.timestamp + 2 days);
        vm.roll(block.number + 230_400);

        vm.recordLogs();
        vm.prank(alice);
        IInfinitySix(INFINITY).withdraw();
        uint256 got = IERC20(I6).balanceOf(alice);

        (uint256 usdtValue, uint256 tokenAmount) = _withdrawnEvent();
        uint256 twap = IInfinitySix(INFINITY).twapPrice(); // refreshed inside withdraw()
        uint256 spot = _spotPrice(); // withdraw() does not touch the pool
        uint256 price = twap > spot ? twap : spot;
        uint256 tokens = (usdtValue * 1e18) / price;

        emit log_named_decimal_uint("honest: USDT owed", usdtValue, 18);
        emit log_named_decimal_uint("honest: TWAP", twap, 18);
        emit log_named_decimal_uint("honest: spot", spot, 18);
        emit log_named_decimal_uint("honest: i6 received", got, 18);

        assertApproxEqAbs(usdtValue, 10.025 ether, 0.01 ether, "two days of 0.5%/day on 1000 USDT");
        assertEq(tokenAmount, tokens - (tokens * 5) / 100, "i6 = owed / max(TWAP, spot), minus 5% burn");
        assertEq(got, tokenAmount, "alice receives the payout");
    }

    function _withdrawnEvent() internal returns (uint256 usdtValue, uint256 tokenAmount) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter == INFINITY && logs[i].topics[0] == Withdrawn.selector) {
                (usdtValue, tokenAmount) = abi.decode(logs[i].data, (uint256, uint256));
                return (usdtValue, tokenAmount);
            }
        }
        revert("no Withdrawn event");
    }
}
