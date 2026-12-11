// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {LPBonusExploit} from "./2026-09-LPBonus.sol";

// Patch verification for LPBonus (MSN LP-reward pool, BSC, Sep 2026).
//
// The fix (patch/fix.diff): the reward index oneshareFIST is accrued per LP token
// (amount * 1e18 / lpToken.totalSupply()) instead of per unit of the pair's LIVE MSN reserve,
// and CalcPendingUser weighs a position by its LP balance (capped at the MSN the user added,
// converted to LP tokens). The reserve no longer scales the index at accrual or the weight at
// payout, so crushing the reserve during accrual and restoring it before a payout gains nothing.
//
// The patched runtime in patch/runtime/<address>.hex is patch/src/LPBonus.sol compiled with the
// on-chain contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2026-09-LPBonus_exp --match-path test/LPBonus_patch.sol -vv

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
}

interface IPair {
    function getReserves() external view returns (uint112 r0, uint112 r1, uint32 ts);
    function swap(uint256 amount0Out, uint256 amount1Out, address to, bytes calldata data) external;
    function mint(address to) external returns (uint256 liquidity);
    function burn(address to) external returns (uint256 amount0, uint256 amount1);
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
}

interface ILPBonus {
    function oneshareFIST() external view returns (uint256);
    function takedFIST(address) external view returns (uint256);
    function userAddAmount(address) external view returns (uint256);
    function CalcPendingUser(address user, uint256 reserverthis) external view returns (uint256);
}

IERC20 constant MSN = IERC20(0xD8B3EF86AFCE18EdbA91fED481ABE22F173597C1);
IERC20 constant FIST = IERC20(0xC9882dEF23bc42D53895b8361D0b1EDC7570Bc6A);
IERC20 constant USDT = IERC20(0x55d398326f99059fF775485246999027B3197955);
IPair constant PAIR = IPair(0xDD95c8a545E98D2C6De4D20aBCC44b104da1E6E5); // FIST/MSN, token0 = FIST, token1 = MSN
address constant LPB = 0x52272524A22f941f5489c1233732797314BB054b;

/// Direct FIST/MSN pair swap at the pair's 0.25% fee, sized from the pair's real post-hook balance
/// (the same helper as the PoC's exploit).
abstract contract PairUser {
    function _pairSwap(address tokenIn, uint256 sendAmt) internal returns (uint256 out) {
        IERC20(tokenIn).transfer(address(PAIR), sendAmt);
        (uint112 r0, uint112 r1,) = PAIR.getReserves();
        if (tokenIn == address(FIST)) {
            uint256 realIn = FIST.balanceOf(address(PAIR)) - r0;
            out = (realIn * 9975 * r1) / (uint256(r0) * 10000 + realIn * 9975);
            PAIR.swap(0, out, address(this), "");
        } else {
            uint256 realIn = MSN.balanceOf(address(PAIR)) - r1;
            out = (realIn * 9975 * r0) / (uint256(r1) * 10000 + realIn * 9975);
            PAIR.swap(out, 0, address(this), "");
        }
    }
}

/// The exploit's steps 1-5a, split into calls and funded with FIST up front instead of a flash
/// swap, so the dust-burn payout can be measured on the patched code (where the full attack reverts).
contract StepAttacker is PairUser {
    function register() external {
        _pairSwap(address(FIST), 539_710_857353); // buy ~140 MSN
        FIST.transfer(address(PAIR), 736_684_445385);
        MSN.transfer(address(PAIR), 140 ether); // fires userAddLP
        PAIR.mint(address(this));
    }

    function crush() external {
        _pairSwap(address(FIST), 12_200_000_000000); // MSN reserve -> ~89.33
    }

    function accrue() external {
        _pairSwap(address(MSN), MSN.balanceOf(address(this))); // fires AddFistFee at the crushed reserve
    }

    function dustBurn() external returns (uint256 claimed) {
        uint256 before = FIST.balanceOf(address(this));
        PAIR.transfer(address(PAIR), 40_372);
        PAIR.burn(address(this)); // fires UserRemoveLp
        claimed = FIST.balanceOf(address(this)) - before;
    }
}

/// An honest LP: buys MSN, adds liquidity, later removes part of it.
contract HonestLP is PairUser {
    function buyMsn(uint256 fistIn) external {
        _pairSwap(address(FIST), fistIn);
    }

    function addLiquidity(uint256 msnAmount) external {
        (uint112 r0, uint112 r1,) = PAIR.getReserves();
        FIST.transfer(address(PAIR), (msnAmount * r0) / r1 + 1);
        MSN.transfer(address(PAIR), msnAmount); // fires userAddLP
        PAIR.mint(address(this));
    }

    function removeLiquidity(uint256 lp) external {
        PAIR.transfer(address(PAIR), lp);
        PAIR.burn(address(this)); // fires UserRemoveLp
    }

    function sellMsn(uint256 amount) external {
        _pairSwap(address(MSN), amount); // a trade: fires AddFistFee (accrual)
    }
}

contract LPBonusPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x52272524a22f941f5489c1233732797314bb054b.hex";
    bytes32 constant TRANSFER_SIG = keccak256("Transfer(address,address,uint256)");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 124_759_920); // same block as the PoC
        vm.label(LPB, "LPBonus");
        vm.label(address(PAIR), "FIST/MSN pair");
    }

    function _applyPatch() internal {
        vm.etch(LPB, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _msnReserve() internal view returns (uint256) {
        (, uint112 r1,) = PAIR.getReserves();
        return r1;
    }

    /// Sum of FIST Transfer events from `from` to `to` in the recorded logs.
    function _fistTransfers(Vm.Log[] memory logs, address from, address to) internal pure returns (uint256 sum) {
        for (uint256 i; i < logs.length; i++) {
            Vm.Log memory l = logs[i];
            if (l.emitter != address(FIST) || l.topics.length != 3 || l.topics[0] != TRANSFER_SIG) continue;
            if (address(uint160(uint256(l.topics[1]))) == from && address(uint160(uint256(l.topics[2]))) == to) {
                sum += abi.decode(l.data, (uint256));
            }
        }
    }

    /// Control: on the original LPBonus the PoC's exploit over-claims and nets ~92.6k USDT.
    function test_vulnerable_overClaimDrainsRewardPool() public {
        uint256 poolBefore = FIST.balanceOf(LPB);
        LPBonusExploit x = new LPBonusExploit();
        x.attack();
        emit log_named_decimal_uint("vulnerable: FIST claimed by the dust burn", x.claimedReward(), 6);
        emit log_named_decimal_uint("vulnerable: FIST funded by the accrual (net)", x.fundedReward(), 6);
        emit log_named_decimal_uint("vulnerable: attacker USDT profit", USDT.balanceOf(address(x)), 18);
        emit log_named_decimal_uint("vulnerable: LPBonus FIST before", poolBefore, 6);
        emit log_named_decimal_uint("vulnerable: LPBonus FIST after", FIST.balanceOf(LPB), 6);
        assertGt(x.claimedReward(), x.fundedReward(), "claim exceeds what the accrual funded");
        assertGt(USDT.balanceOf(address(x)), 90_000e18, "attacker profits");
        assertLt(FIST.balanceOf(LPB), poolBefore, "reward pool drained below its starting balance");
    }

    /// The same exploit against the patched LPBonus: the dust burn now pays only the attacker's LP
    /// share of the accrual, the attack cannot repay its flash loan, and the whole tx reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 poolBefore = FIST.balanceOf(LPB);
        uint256 indexBefore = ILPBonus(LPB).oneshareFIST();
        LPBonusExploit x = new LPBonusExploit();
        vm.expectRevert(bytes("BEP20: transfer amount exceeds balance"));
        x.attack();
        emit log_named_decimal_uint("patched: LPBonus FIST after the attack", FIST.balanceOf(LPB), 6);
        emit log_named_decimal_uint("patched: attacker USDT", USDT.balanceOf(address(x)), 18);
        assertEq(FIST.balanceOf(LPB), poolBefore, "reward pool untouched");
        assertEq(ILPBonus(LPB).oneshareFIST(), indexBefore, "index untouched");
        assertEq(USDT.balanceOf(address(x)), 0, "no profit");
    }

    /// The attack's steps without the flash swap: on the patched code the dust burn's payout is the
    /// attacker's LP share of the FIST the accrual bought, not a reserve-inflated multiple of it.
    function test_patched_dustClaimLimitedToLpShare() public {
        _applyPatch();
        StepAttacker a = new StepAttacker();
        deal(address(FIST), address(a), 13_481_395_302739);
        a.register();
        a.crush();
        emit log_named_decimal_uint("patched: MSN reserve at accrual", _msnReserve(), 18);

        vm.recordLogs();
        a.accrue();
        uint256 gross = _fistTransfers(vm.getRecordedLogs(), address(PAIR), LPB); // FIST the fee swap bought
        uint256 lp = PAIR.balanceOf(address(a));
        uint256 supply = PAIR.totalSupply();
        emit log_named_decimal_uint("patched: MSN reserve at payout", _msnReserve(), 18);

        uint256 claimed = a.dustBurn();
        uint256 fairShare = (gross * lp) / supply;
        emit log_named_decimal_uint("patched: FIST bought by the accrual", gross, 6);
        emit log_named_decimal_uint("patched: attacker LP share of it", fairShare, 6);
        emit log_named_decimal_uint("patched: FIST claimed by the dust burn", claimed, 6);
        assertGt(claimed, 0, "the position still earns rewards");
        assertLt(claimed, gross, "never more than the accrual funded");
        assertApproxEqRel(claimed, fairShare, 0.01e18, "claim = LP share of the accrual");
    }

    /// The pending reward is the same whatever reserve the MSN hook passes in.
    function _assertPendingIgnoresReserve(address user) internal {
        uint256 r = _msnReserve();
        uint256 pending = ILPBonus(LPB).CalcPendingUser(user, r);
        assertGt(pending, 0, "reward pending");
        assertEq(ILPBonus(LPB).CalcPendingUser(user, r / 5), pending, "pending independent of a crushed reserve");
        assertEq(ILPBonus(LPB).CalcPendingUser(user, r * 5), pending, "pending independent of an inflated reserve");
    }

    /// Honest flow on the patched code: an LP who adds liquidity earns exactly its LP share of a later
    /// trade's fee, independent of the reserve passed at payout, and is paid when it next adds liquidity.
    function test_patched_honestLpEarnsProRataReward() public {
        _applyPatch();
        HonestLP alice = new HonestLP();
        HonestLP bob = new HonestLP();
        deal(address(FIST), address(alice), 3_000_000e6);
        deal(address(FIST), address(bob), 3_000_000e6);

        alice.buyMsn(1_000_000e6);
        alice.addLiquidity((MSN.balanceOf(address(alice)) * 9) / 10); // keep 10% to top up later
        uint256 aliceLp = PAIR.balanceOf(address(alice));
        assertGt(aliceLp, 0, "alice holds LP");
        assertEq(ILPBonus(LPB).takedFIST(address(alice)), ILPBonus(LPB).oneshareFIST(), "alice registered at the current index");

        // A trader buys and sells MSN: the sale's fee is swapped to FIST and accrued.
        bob.buyMsn(1_000_000e6);
        vm.recordLogs();
        bob.sellMsn(MSN.balanceOf(address(bob)));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 gross = _fistTransfers(logs, address(PAIR), LPB); // FIST the fee swap bought
        uint256 paidDuringTrade = _fistTransfers(logs, LPB, address(alice)); // BonusSEND's loop may pay her
        uint256 fairShare = (gross * aliceLp) / PAIR.totalSupply();
        _assertPendingIgnoresReserve(address(alice));

        // Alice tops up her position: userAddLP settles her pending reward first.
        vm.recordLogs();
        alice.addLiquidity(MSN.balanceOf(address(alice)));
        uint256 reward = paidDuringTrade + _fistTransfers(vm.getRecordedLogs(), LPB, address(alice));

        emit log_named_decimal_uint("patched: FIST bought by the trade's fee", gross, 6);
        emit log_named_decimal_uint("patched: alice LP share of it", fairShare, 6);
        emit log_named_decimal_uint("patched: alice reward received", reward, 6);
        assertGt(reward, 0, "alice is paid a reward");
        assertApproxEqRel(reward, fairShare, 0.001e18, "reward = alice's LP share of the fee");
        assertEq(ILPBonus(LPB).takedFIST(address(alice)), ILPBonus(LPB).oneshareFIST(), "alice settled up to date");

        // Removing liquidity still works and returns her underlying tokens.
        uint256 fistBefore = FIST.balanceOf(address(alice));
        alice.removeLiquidity(PAIR.balanceOf(address(alice)));
        assertEq(PAIR.balanceOf(address(alice)), 0, "position closed");
        assertGt(FIST.balanceOf(address(alice)), fistBefore, "underlying FIST returned");
        assertGt(MSN.balanceOf(address(alice)), 0, "underlying MSN returned");
    }
}
