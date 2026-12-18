// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {UNCXVestingExploit, IERC20, IVestingManager} from "./UNCXSmartTokenVesting_exp.sol";

// Patch verification for the UNCX Smart Token Vesting share double-debit (Oct 2026).
//
// The fix (patch/fix.diff): VestingManager.cancel() floors the position's kept shares at
// schedule.released. Shares that release() already paid out (and already subtracted from
// _totalTokenShares) are then never subtracted from _totalTokenShares a second time.
// The patched runtime in patch/runtime/<address>.hex is the patched verified source compiled
// with the on-chain contract's exact settings (solc 0.8.27, via-IR, 5 runs), immutables
// carried over; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2026-10-UNCXSmartTokenVesting_exp --match-path test/UNCXSmartTokenVesting_patch.sol -vv

contract UNCXSmartTokenVestingPatchTest is Test {
    uint256 internal constant ATTACK_BLOCK = 26191745;
    string internal constant MAINNET_ARCHIVE = "https://eth-mainnet.public.blastapi.io";
    string internal constant PATCHED_RUNTIME = "patch/runtime/0xa98f06312b7614523d0f5e725e15fd20fb1b99f5.hex";

    address internal constant VM_ADDR = 0xA98F06312b7614523d0f5e725e15fd20fB1b99F5;
    IVestingManager internal constant MANAGER = IVestingManager(VM_ADDR);

    address internal constant EDGEN = 0xAa9806c938836627Ed1a41Ae871c7E1889AE02Ca;
    address internal constant ZC = 0x4E67DB19044549fF420860834c91b45BaD298722;
    address internal constant PEPE = 0xA9E8aCf069C58aEc8825542845Fd754e41a9489A;
    address internal constant LOOP = 0x00000000000050806673B532D7486ac114c1De3F;
    address internal constant PAAL = 0x14feE680690900BA0ccCfC76AD70Fd1b95D10e16;

    // Patched run, EDGEN leg: balance at the V3 repay vs. principal 131,769,607.36 + 1% fee.
    uint256 internal constant EDGEN_HELD_AT_REPAY = 81_405_544_672_839_623_230_790_432;
    uint256 internal constant EDGEN_OWED_AT_REPAY = 133_087_303_429_741_125_047_041_063;

    function setUp() public {
        vm.createSelectFork(MAINNET_ARCHIVE, ATTACK_BLOCK - 1);
        vm.warp(1_791_992_999); // same timestamp as the PoC: the attacker's create tranches are fully vested
        vm.label(VM_ADDR, "VestingManager");
    }

    function _applyPatch() internal {
        vm.etch(VM_ADDR, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _tokens() internal pure returns (address[5] memory t) {
        t = [EDGEN, ZC, PEPE, LOOP, PAAL];
    }

    function _balances(address who) internal view returns (uint256[5] memory b) {
        address[5] memory t = _tokens();
        for (uint256 i; i < 5; i++) b[i] = IERC20(t[i]).balanceOf(who);
    }

    function _newExploit() internal returns (UNCXVestingExploit atk) {
        atk = new UNCXVestingExploit();
        vm.deal(address(atk), 1 ether); // the 0.05 ETH flat fee per created vesting, as in the PoC
    }

    /// Control: on the original code the same exploit keeps ~55.6M EDGEN (plus the other four
    /// tokens) after every flash loan is repaid, paid out of other vesters' deposits.
    function test_vulnerable_exploitDrainsOtherVesters() public {
        uint256[5] memory poolBefore = _balances(VM_ADDR);
        UNCXVestingExploit atk = _newExploit();
        atk.attack();
        uint256[5] memory got = _balances(address(atk));
        uint256[5] memory poolAfter = _balances(VM_ADDR);
        emit log_named_decimal_uint("vulnerable: EDGEN kept by exploit", got[0], 18);
        emit log_named_decimal_uint("vulnerable: EDGEN lost by VestingManager", poolBefore[0] - poolAfter[0], 18);
        emit log_named_decimal_uint("vulnerable: ZC kept by exploit", got[1], 18);
        emit log_named_decimal_uint("vulnerable: PAAL kept by exploit", got[4], 9);
        assertGt(got[0], 55_000_000e18, "EDGEN drained");
        assertGt(got[1], 9_000_000e18, "ZC drained");
        assertGt(got[4], 100_000e9, "PAAL drained");
        assertGt(poolBefore[0] - poolAfter[0], 55_000_000e18, "VestingManager lost other vesters' EDGEN");
    }

    /// Patched: the same attack reverts in its first (EDGEN) leg. Without the second debit of
    /// _totalTokenShares the payout position is paid only its own deposit, the 49.7M EDGEN
    /// donation stays in the pool, and the exploit cannot repay the Uniswap V3 flash loan.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256[5] memory poolBefore = _balances(VM_ADDR);
        UNCXVestingExploit atk = _newExploit();
        // The Uniswap V3 repay (principal + 1% fee) fails: the exploit holds 81.41M EDGEN, owes 133.09M.
        vm.expectRevert(
            abi.encodeWithSelector(
                bytes4(keccak256("ERC20InsufficientBalance(address,uint256,uint256)")),
                address(atk),
                EDGEN_HELD_AT_REPAY,
                EDGEN_OWED_AT_REPAY
            )
        );
        atk.attack();
        uint256[5] memory got = _balances(address(atk));
        uint256[5] memory poolAfter = _balances(VM_ADDR);
        emit log_named_decimal_uint("patched: EDGEN kept by exploit", got[0], 18);
        emit log_named_decimal_uint("patched: VestingManager EDGEN before", poolBefore[0], 18);
        emit log_named_decimal_uint("patched: VestingManager EDGEN after", poolAfter[0], 18);
        for (uint256 i; i < 5; i++) {
            assertEq(got[i], 0, "exploit keeps nothing");
            assertEq(poolAfter[i], poolBefore[i], "other vesters' tokens stay in the VestingManager");
        }
    }

    // ----- functionality: the patched manager still vests, releases, tops up and cancels -----

    error NoTokensToRelease();

    address internal alice = makeAddr("alice"); // creator
    address internal bob = makeAddr("bob"); // beneficiary
    address internal carol = makeAddr("carol"); // another vester in the same EDGEN pool

    function _exemptAndFund(address who, uint256 amount) internal {
        vm.prank(IOwnable(VM_ADDR).owner());
        IFeeAdmin(VM_ADDR).setCreatorFeeExempt(who, true); // keep the arithmetic exact (no token fee)
        deal(EDGEN, who, amount);
        vm.prank(who);
        IERC20(EDGEN).approve(VM_ADDR, type(uint256).max);
    }

    function _tranches(uint256 t0, uint256 t1, uint256 amount)
        internal
        pure
        returns (IVestingManager.TimeAmount[] memory t)
    {
        t = new IVestingManager.TimeAmount[](2);
        t[0] = IVestingManager.TimeAmount(t0, 0, 0); // eqType 0 = LINEAR
        t[1] = IVestingManager.TimeAmount(t1, amount, 0);
    }

    /// A half-vested soft vesting: the beneficiary releases the vested half, the creator cancels
    /// and gets the unvested half back, and nothing more is releasable. The fix does not bind here
    /// (the kept shares already exceed what was released), so the result is the original one.
    function test_patched_releaseThenCancelSplitsCorrectly() public {
        _applyPatch();
        uint256 amount = 1_000_000e18;
        _exemptAndFund(alice, amount);
        uint256 poolBefore = IERC20(EDGEN).balanceOf(VM_ADDR);

        vm.prank(alice);
        uint256 id = MANAGER.createVesting(
            EDGEN, _tranches(block.timestamp - 50, block.timestamp + 50, amount), bob, true, false, false, false
        );

        vm.prank(bob);
        MANAGER.release(id);
        uint256 bobGot = IERC20(EDGEN).balanceOf(bob);
        emit log_named_decimal_uint("patched: bob released (50% vested)", bobGot, 18);
        assertApproxEqRel(bobGot, amount / 2, 1e9, "bob gets the vested half");

        vm.prank(alice);
        MANAGER.cancel(id);
        uint256 aliceGot = IERC20(EDGEN).balanceOf(alice);
        emit log_named_decimal_uint("patched: alice refunded on cancel", aliceGot, 18);
        assertEq(aliceGot, amount / 2, "alice gets the unvested half back");

        vm.prank(bob);
        vm.expectRevert(NoTokensToRelease.selector);
        MANAGER.release(id);

        assertApproxEqAbs(IERC20(EDGEN).balanceOf(VM_ADDR), poolBefore, 1e6, "pool back where it started");
    }

    /// The sequence the attack abuses, done honestly: a fully vested soft position is released,
    /// topped up with a future tranche and cancelled. The creator gets exactly its deposits back,
    /// and another vester in the same pool is still paid exactly her own deposit.
    function test_patched_releaseTopUpCancelKeepsOtherVestersWhole() public {
        _applyPatch();
        uint256 a = 2_000_000e18; // first deposit, fully vested
        uint256 t = 1_000_000e18; // top-up, vesting in the future
        uint256 y = 500_000e18; // carol's vesting
        _exemptAndFund(alice, a + t + y);
        uint256 poolBefore = IERC20(EDGEN).balanceOf(VM_ADDR);

        vm.startPrank(alice);
        uint256 carolId = MANAGER.createVesting(
            EDGEN, _tranches(block.timestamp - 2, block.timestamp - 1, y), carol, false, false, false, false
        );
        uint256 helper = MANAGER.createVesting(
            EDGEN, _tranches(block.timestamp - 2, block.timestamp - 1, a), alice, true, false, false, true
        );
        MANAGER.release(helper);
        IVestingManager.TimeAmount[] memory up = new IVestingManager.TimeAmount[](2);
        up[0] = IVestingManager.TimeAmount(block.timestamp + 100, a, 0);
        up[1] = IVestingManager.TimeAmount(block.timestamp + 200, a + t, 0);
        MANAGER.topUpVesting(helper, up);
        MANAGER.cancel(helper);
        vm.stopPrank();
        uint256 aliceBack = IERC20(EDGEN).balanceOf(alice);
        emit log_named_decimal_uint("patched: alice got back (release + cancel refund)", aliceBack, 18);
        assertApproxEqRel(aliceBack, a + t, 1e9, "creator gets its own deposits back, no more");

        vm.prank(carol);
        MANAGER.release(carolId);
        uint256 carolGot = IERC20(EDGEN).balanceOf(carol);
        emit log_named_decimal_uint("patched: carol released", carolGot, 18);
        assertApproxEqRel(carolGot, y, 1e9, "carol is paid her own deposit");
        assertApproxEqAbs(IERC20(EDGEN).balanceOf(VM_ADDR), poolBefore, 1e6, "the other vesters' EDGEN is untouched");
    }
}

interface IOwnable {
    function owner() external view returns (address);
}

interface IFeeAdmin {
    function setCreatorFeeExempt(address creator, bool isExempt) external;
}
