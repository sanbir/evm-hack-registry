// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {Exploit, INcufi} from "./INcufi_exp.sol";

// Patch verification for the INcufi (AkitaDefender) drain, BSC, June 2024.
//
// The fix (patch/fix.diff) adds two guards and changes nothing else:
//   1. STAKE() requires an owner-configured lock period: require(ApyLock[day] > 0).
//      A day = 0 stake (withdrawable a second later) no longer pays referral commission.
//   2. swapCommision() redeems at most the caller's own commisionAmount and debits it,
//      so AKITADEF that was not earned as commission cannot be swapped 1:1 for BUSD.
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2024-06-INcufi_exp --match-path test/INcufi_patch.sol -vv

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface INcufiFull {
    function owner() external view returns (address);
    function register(address referrer) external;
    function STAKE(uint256 amout, uint256 day, uint256 countryid) external;
    function withdral(uint256 id) external;
    function swapCommision(uint256 amount) external;
    function setLockAPY(uint256 day, uint256 APY) external;
    function commisionAmount(address) external view returns (uint256);
    function ApyLock(uint256) external view returns (uint256);
}

contract INcufiPatchTest is Test {
    IERC20Min constant BUSD = IERC20Min(0x55d398326f99059fF775485246999027B3197955);
    IERC20Min constant AKITADEF = IERC20Min(0x3213573C46eb905bA17F0Bb650E10C2352552e8a);
    INcufiFull constant NCUFI = INcufiFull(0x80df77b2Ae5828FF499A735ee823D6CD7Cf95f5a);
    // Already registered on-chain (the PoC's Money helper registers under it).
    address constant SEED_REFERRER = 0xcFa207a442084a2c343996D09f06b40970247afF;
    uint256 constant TREASURY = 59_643.218325 ether; // INcufi's BUSD at the fork block
    string constant PATCHED_RUNTIME = "patch/runtime/0x80df77b2ae5828ff499a735ee823d6cd7cf95f5a.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 39_729_927);
        vm.label(address(NCUFI), "INcufi");
        vm.label(address(BUSD), "BUSD");
        vm.label(address(AKITADEF), "AKITADEF");
    }

    function _applyPatch() internal {
        vm.etch(address(NCUFI), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The DeFiHackLabs attack, unchanged: test/INcufi_exp.sol's Exploit contract
    /// (100 x STAKE(10,000 BUSD, day = 0) + withdral + harvest, then swapCommision).
    function _newExploit() internal returns (Exploit e) {
        e = new Exploit();
        deal(address(BUSD), address(e), 50_000 ether);
    }

    // ------------------------------------------------------------------ control

    /// Control: on the original code the attack empties INcufi's BUSD treasury.
    function test_vulnerable_exploitDrainsTreasury() public {
        assertEq(BUSD.balanceOf(address(NCUFI)), TREASURY);
        Exploit e = _newExploit();
        // 100 loops of listMyoID() over INcufi's whole order book exceed forge's default
        // 2^30 test gas when the attack runs as a sub-call; gas is not what is tested here.
        vm.pauseGasMetering();
        e.attack();
        vm.resumeGasMetering();
        emit log_named_decimal_uint("vulnerable: attacker BUSD", BUSD.balanceOf(address(e)), 18);
        emit log_named_decimal_uint("vulnerable: INcufi BUSD left", BUSD.balanceOf(address(NCUFI)), 18);
        assertEq(BUSD.balanceOf(address(NCUFI)), 0, "treasury drained");
        assertEq(BUSD.balanceOf(address(e)), 50_000 ether + TREASURY, "attacker gains the whole treasury");
    }

    /// Control: on the original code any registered holder of AKITADEF swaps it 1:1
    /// for BUSD, earned or not.
    function test_vulnerable_unearnedAkitadefRedeemed() public {
        address mallory = makeAddr("mallory");
        vm.prank(mallory);
        NCUFI.register(SEED_REFERRER);
        assertEq(NCUFI.commisionAmount(mallory), 0);
        deal(address(AKITADEF), mallory, 10_000 ether);
        vm.startPrank(mallory);
        AKITADEF.approve(address(NCUFI), type(uint256).max);
        NCUFI.swapCommision(10_000 ether);
        vm.stopPrank();
        assertEq(BUSD.balanceOf(mallory), 10_000 ether, "10,000 BUSD out for unearned AKITADEF");
    }

    // ------------------------------------------------------------------ patched

    /// The same attack against the patched code: the first day = 0 STAKE reverts,
    /// so nothing is farmed and the treasury keeps every wei.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        Exploit e = _newExploit();
        uint256 akitaBefore = AKITADEF.balanceOf(address(NCUFI));

        vm.expectRevert(bytes("invalid lock period"));
        e.attack();

        emit log_named_decimal_uint("patched: attacker BUSD", BUSD.balanceOf(address(e)), 18);
        emit log_named_decimal_uint("patched: INcufi BUSD", BUSD.balanceOf(address(NCUFI)), 18);
        assertEq(BUSD.balanceOf(address(NCUFI)), TREASURY, "treasury untouched");
        assertEq(BUSD.balanceOf(address(e)), 50_000 ether, "attacker gains nothing");
        assertEq(AKITADEF.balanceOf(address(NCUFI)), akitaBefore, "no commission paid out");
        assertEq(AKITADEF.balanceOf(address(e)), 0, "no AKITADEF farmed");
    }

    /// Second guard: AKITADEF that was not earned as commission cannot be swapped.
    function test_patched_unearnedAkitadefNotRedeemable() public {
        _applyPatch();
        address mallory = makeAddr("mallory");
        vm.prank(mallory);
        NCUFI.register(SEED_REFERRER);
        deal(address(AKITADEF), mallory, 10_000 ether);
        vm.startPrank(mallory);
        AKITADEF.approve(address(NCUFI), type(uint256).max);
        vm.expectRevert(bytes("exceeds earned commission"));
        NCUFI.swapCommision(10_000 ether);
        vm.stopPrank();
        assertEq(BUSD.balanceOf(mallory), 0);
        assertEq(BUSD.balanceOf(address(NCUFI)), TREASURY, "treasury untouched");
    }

    /// Honest flow on the patched code: a 90-day stake pays the sponsor its commission,
    /// the sponsor swaps up to what it earned (and no more), and the staker gets the
    /// principal back after the lock.
    function test_patched_stakeCommissionSwapAndWithdraw() public {
        _applyPatch();
        // The live contract offers 30-day (APY 24) and 90-day (APY 30) locks; the fork
        // state snapshot only carries the slots the original PoC touched, so restore the
        // 90-day entry through the owner's own setter.
        vm.prank(NCUFI.owner());
        NCUFI.setLockAPY(90, 30);

        address bob = makeAddr("bob"); // sponsor
        address alice = makeAddr("alice"); // staker
        vm.prank(bob);
        NCUFI.register(SEED_REFERRER);
        vm.prank(alice);
        NCUFI.register(bob);

        deal(address(BUSD), alice, 10_000 ether);
        vm.startPrank(alice);
        BUSD.approve(address(NCUFI), type(uint256).max);
        vm.expectRevert(bytes("invalid lock period"));
        NCUFI.STAKE(10_000 ether, 0, 1); // no zero-day stake
        NCUFI.STAKE(10_000 ether, 90, 1);
        vm.stopPrank();

        uint256 id = _lastOrderId(alice);
        assertEq(AKITADEF.balanceOf(bob), 1_000 ether, "sponsor paid 10% in AKITADEF");
        assertEq(NCUFI.commisionAmount(bob), 1_000 ether, "commission recorded");
        assertGe(NCUFI.commisionAmount(SEED_REFERRER), 500 ether, "2nd level recorded");

        uint256 treasuryBefore = BUSD.balanceOf(address(NCUFI));
        vm.startPrank(bob);
        AKITADEF.approve(address(NCUFI), type(uint256).max);
        NCUFI.swapCommision(600 ether);
        assertEq(BUSD.balanceOf(bob), 600 ether, "earned commission swaps 1:1");
        assertEq(NCUFI.commisionAmount(bob), 400 ether, "ledger debited");
        vm.expectRevert(bytes("exceeds earned commission"));
        NCUFI.swapCommision(401 ether);
        NCUFI.swapCommision(400 ether);
        vm.stopPrank();
        assertEq(BUSD.balanceOf(bob), 1_000 ether);
        assertEq(NCUFI.commisionAmount(bob), 0);
        assertEq(BUSD.balanceOf(address(NCUFI)), treasuryBefore - 1_000 ether);

        // The principal is locked for 90 days, then fully refunded.
        vm.prank(alice);
        vm.expectRevert(bytes("not your order"));
        NCUFI.withdral(id);
        vm.warp(block.timestamp + 90 days + 1);
        vm.prank(alice);
        NCUFI.withdral(id);
        assertEq(BUSD.balanceOf(alice), 10_000 ether, "principal back after the lock");
    }

    function _lastOrderId(address who) internal returns (uint256) {
        vm.prank(who);
        INcufi.order[] memory orders = INcufi(address(NCUFI)).listMyoID();
        require(orders.length > 0, "order not found");
        return orders[orders.length - 1].id;
    }
}
