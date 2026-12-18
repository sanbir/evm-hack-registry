// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {AttackContract} from "./ABCCApp_exp.sol";

// Patch verification for the ABCCApp exploit (BSC, Aug 2025).
//
// The fix (patch/fix.diff): addFixedDay() gets the onlyOwner modifier that every other
// admin setter of ABCCApp already carries, so only the owner can move the fixedDay offset
// that getCanClaimUSDT() adds to the vesting clock. patch/runtime/<address>.hex is the
// patched source (patch/src/contract/abcc/ABCCApp.sol) compiled with the on-chain
// contract's exact compiler settings, immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the code the EVM Playground runs
// in "Patched" mode.
//
// The sparse fork state lacks ABCCApp slot 0 (Ownable._owner): the vulnerable run never
// reads it. setUp() writes its real value at the fork block (same as the overlay's
// storageOverrides).
//
// Run: _shared/run_poc.sh 2025-08-ABCCApp_exp --match-path test/ABCCApp_patch.sol -vv

interface IABCC {
    error OwnableUnauthorizedAccount(address account);

    function owner() external view returns (address);
    function fixedDay() external view returns (uint256);
    function getFixedDay() external view returns (uint256);
    function addFixedDay(uint256 target) external;
    function deposit(uint256 number, address referer) external;
    function claimDDDD() external;
    function getCanClaimUSDT(address target)
        external
        view
        returns (uint256 totalUSDT, uint256 staticUSDT, uint256 dynamicUSDT);
}

contract ABCCAppPatchTest is Test {
    IABCC constant ABCC = IABCC(0x1bC016C00F8d603c41A582d5Da745905B9D034e5);
    IERC20 constant BUSD = IERC20(0x55d398326f99059fF775485246999027B3197955);
    IERC20 constant DDDD = IERC20(0x422cBee1289AAE4422eDD8fF56F6578701Bb2878);
    address constant REAL_OWNER = 0x58B0525c68f1E9fD7Fc5b7d21AB5c235320b1a48;
    string constant PATCHED_RUNTIME = "patch/runtime/0x1bc016c00f8d603c41a582d5da745905b9d034e5.hex";
    // The fork state already has code at this test contract's first CREATE address (the
    // original test fails with CreateCollision), so the attack contract is deployed with CREATE2.
    bytes32 constant SALT = bytes32("abccapp-patch");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 58_615_055 - 1);
        // Ownable._owner (slot 0) at block 58,615,054, read with cast storage on BSC.
        vm.store(address(ABCC), bytes32(uint256(0)), bytes32(uint256(uint160(REAL_OWNER))));
        vm.label(address(ABCC), "ABCCApp");
        vm.label(address(BUSD), "BUSD");
        vm.label(address(DDDD), "DDDD");
    }

    function _applyPatch() internal {
        vm.etch(address(ABCC), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the unpatched contract pays the full 2x credit at once (same attack, same block).
    function test_vulnerable_reserveDrained() public {
        uint256 reserveBefore = DDDD.balanceOf(address(ABCC));
        uint256 busdBefore = BUSD.balanceOf(address(this));
        AttackContract attacker = new AttackContract{salt: SALT}();
        attacker.start();
        uint256 profit = BUSD.balanceOf(address(this)) - busdBefore;
        emit log_named_decimal_uint("vulnerable: attacker BUSD profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: ABCCApp DDDD before", reserveBefore, 18);
        emit log_named_decimal_uint("vulnerable: ABCCApp DDDD after", DDDD.balanceOf(address(ABCC)), 18);
        assertGt(profit, 10_000 ether, "vulnerable ABCCApp should be drained");
        assertLt(DDDD.balanceOf(address(ABCC)), reserveBefore / 100, "reserve emptied");
    }

    /// The patched contract: the same attack reverts at addFixedDay(); nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 reserveBefore = DDDD.balanceOf(address(ABCC));
        uint256 busdBefore = BUSD.balanceOf(address(this));
        AttackContract attacker = new AttackContract{salt: SALT}();
        vm.expectRevert(abi.encodeWithSelector(IABCC.OwnableUnauthorizedAccount.selector, address(attacker)));
        attacker.start();
        emit log_named_decimal_uint("patched: ABCCApp DDDD before", reserveBefore, 18);
        emit log_named_decimal_uint("patched: ABCCApp DDDD after", DDDD.balanceOf(address(ABCC)), 18);
        assertEq(DDDD.balanceOf(address(ABCC)), reserveBefore, "DDDD reserve untouched");
        assertEq(BUSD.balanceOf(address(this)), busdBefore, "attacker gains nothing");
        assertEq(ABCC.fixedDay(), 0, "vesting clock not moved");
        (uint256 claimable,,) = ABCC.getCanClaimUSDT(address(attacker));
        assertEq(claimable, 0, "no credit left behind");
    }

    /// Honest flow on the patched contract: vesting pays one day's share per real day,
    /// and the owner can still move the settlement offset.
    function test_patched_vestingAndOwnerOffsetStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        deal(address(BUSD), alice, 1_000 ether);

        vm.startPrank(alice);
        BUSD.approve(address(ABCC), type(uint256).max);
        ABCC.deposit(10, address(0)); // 10 x 100 BUSD; credit 2,000 BUSD at 0.5%/day = 10 BUSD/day
        (uint256 claimable,,) = ABCC.getCanClaimUSDT(alice);
        assertEq(claimable, 0, "nothing vested yet");
        vm.expectRevert(bytes("E0"));
        ABCC.claimDDDD();

        // A depositor can no longer move the clock.
        vm.expectRevert(abi.encodeWithSelector(IABCC.OwnableUnauthorizedAccount.selector, alice));
        ABCC.addFixedDay(1_000_000_000);
        vm.stopPrank();

        // Ten real days vest exactly ten daily shares.
        vm.warp(block.timestamp + 10 days);
        (claimable,,) = ABCC.getCanClaimUSDT(alice);
        assertEq(claimable, 100 ether, "10 days x 10 BUSD");
        vm.prank(alice);
        ABCC.claimDDDD();
        assertGt(DDDD.balanceOf(alice), 0, "alice is paid in DDDD");
        (claimable,,) = ABCC.getCanClaimUSDT(alice);
        assertEq(claimable, 0, "claimed");

        // The owner still controls the settlement offset.
        vm.prank(REAL_OWNER);
        ABCC.addFixedDay(1);
        assertEq(ABCC.fixedDay(), 1);
        assertEq(ABCC.getFixedDay(), 1 days);
    }
}
