// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {DripsDaiHubExploit} from "./2026-07-DripsDaiHub.sol";

// Patch verification for the Drips Network DaiDripsHub give() int128 cast (Jul 2026).
//
// The fix (patch/fix.diff): _give() requires amt <= uint128(type(int128).max) before it
// credits the receiver and calls _transfer(user, -int128(amt)). Every accepted amount then
// fits in int128, so the signed transfer is never positive for a give and cannot select the
// reserve-withdraw branch. The patched runtime in patch/runtime/<address>.hex is the patched
// DaiDripsHub source compiled with the on-chain contract's exact settings (immutables carried
// over); it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the
// EVM Playground runs in "Patched" mode. The hub proxy delegatecalls into that implementation.
//
// Run offline: _shared/run_poc.sh 2026-07-DripsDaiHub_exp --match-path test/DripsDaiHub_patch.sol -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

struct SplitsReceiver {
    address receiver;
    uint32 weight;
}

interface IDaiDripsHubLike {
    function give(address receiver, uint128 amt) external;
    function collect(address user, SplitsReceiver[] memory currReceivers)
        external
        returns (uint128 collected, uint128 split);
    function collectable(address user, SplitsReceiver[] memory currReceivers)
        external
        view
        returns (uint128 collected, uint128 split);
}

contract DripsDaiHubPatchTest is Test {
    address constant ATTACKER = 0x84dA7a5e2315Eb798f04B75554AeB15047269CCE;
    address constant HUB = 0x73043143e0A6418cc45d82D4505B096b802FD365; // ManagedDripsHubProxy
    address constant HUB_IMPL = 0x8d321e80487356c846F34456d31cE761776eF697; // DaiDripsHub
    address constant RESERVE = 0xF9BBb2dF44cfe46e501cf91c99B2f8FeF9D9d44A;
    address constant DAI = 0x6B175474E89094C44Da98b954EedeAC495271d0F;
    uint256 constant FORK_BLOCK = 25_529_926;
    uint256 constant RESERVE_BALANCE = 24_882_995_421_947_667_857_715;
    string constant PATCHED_RUNTIME = "patch/runtime/0x8d321e80487356c846f34456d31ce761776ef697.hex";

    IERC20Like constant dai = IERC20Like(DAI);
    IDaiDripsHubLike constant hub = IDaiDripsHubLike(HUB);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(HUB, "DaiDripsHub proxy");
        vm.label(HUB_IMPL, "DaiDripsHub");
        vm.label(RESERVE, "DaiReserve");
        vm.label(DAI, "DAI");
    }

    function _applyPatch() internal {
        vm.etch(HUB_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The Playground's exploit contract (test/2026-07-DripsDaiHub.sol), deployed for the
    /// attacker EOA; attack() is called by the attacker as in the Playground recording.
    function _deployExploit() internal returns (DripsDaiHubExploit exploit) {
        exploit = new DripsDaiHubExploit(ATTACKER);
    }

    /// Control: on the original implementation the attack drains DaiReserve to the attacker.
    function test_vulnerable_giveCastDrainsReserve() public {
        assertEq(dai.balanceOf(RESERVE), RESERVE_BALANCE, "fork reserve balance");
        DripsDaiHubExploit exploit = _deployExploit();
        uint256 attackerBefore = dai.balanceOf(ATTACKER);

        vm.prank(ATTACKER);
        exploit.attack();

        uint256 profit = dai.balanceOf(ATTACKER) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: attacker DAI profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: reserve DAI after", dai.balanceOf(RESERVE), 18);
        assertEq(profit, RESERVE_BALANCE, "attacker receives the whole reserve");
        assertEq(dai.balanceOf(RESERVE), 0, "reserve emptied");
    }

    /// Patched: the same attack reverts in _give and the reserve keeps every DAI.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        DripsDaiHubExploit exploit = _deployExploit();
        uint256 attackerBefore = dai.balanceOf(ATTACKER);

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("Given amount too high"));
        exploit.attack();

        emit log_named_decimal_uint("patched: attacker DAI after", dai.balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("patched: reserve DAI after", dai.balanceOf(RESERVE), 18);
        assertEq(dai.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
        assertEq(dai.balanceOf(RESERVE), RESERVE_BALANCE, "reserve keeps its DAI");
        assertEq(dai.balanceOf(address(exploit)), 0, "exploit holds no DAI");
    }

    /// Patched: the direct hub.give path (the PoC's testCleanGiveCast) and the smallest
    /// wrapping amount, type(int128).max + 1, are rejected too.
    function test_patched_directGiveAboveInt128MaxReverts() public {
        _applyPatch();
        address eve = makeAddr("eve");
        uint128 crafted = uint128(type(uint128).max - uint128(RESERVE_BALANCE) + 1);

        vm.prank(eve);
        vm.expectRevert(bytes("Given amount too high"));
        hub.give(eve, crafted);

        vm.prank(eve);
        vm.expectRevert(bytes("Given amount too high"));
        hub.give(eve, uint128(type(int128).max) + 1);

        assertEq(dai.balanceOf(eve), 0, "eve gets nothing");
        assertEq(dai.balanceOf(RESERVE), RESERVE_BALANCE, "reserve keeps its DAI");
    }

    /// Patched: an honest give still debits the giver into the reserve, and the receiver
    /// collects exactly the given amount from it.
    function test_patched_giveAndCollectStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        uint128 amt = 100 ether; // 100 DAI
        deal(DAI, alice, amt);

        // The offline anvil_state.json only holds storage the attack touched. On mainnet the hub
        // approved the reserve for type(uint256).max in setReserve() (DAI.allowance(hub, reserve)
        // at block 25529926 = 2^256-1, checked against an archive RPC); restore that slot.
        vm.prank(HUB);
        dai.approve(RESERVE, type(uint256).max);

        vm.startPrank(alice);
        dai.approve(HUB, amt);
        hub.give(bob, amt);
        vm.stopPrank();

        assertEq(dai.balanceOf(alice), 0, "alice paid the gift");
        assertEq(dai.balanceOf(RESERVE), RESERVE_BALANCE + amt, "gift deposited into the reserve");

        SplitsReceiver[] memory none = new SplitsReceiver[](0);
        (uint128 collectableAmt,) = hub.collectable(bob, none);
        assertEq(collectableAmt, amt, "bob can collect the gift");

        vm.prank(bob);
        (uint128 collected,) = hub.collect(bob, none);
        assertEq(collected, amt, "collected amount");
        assertEq(dai.balanceOf(bob), amt, "bob received the gift");
        assertEq(dai.balanceOf(RESERVE), RESERVE_BALANCE, "reserve back to its original balance");
        emit log_named_decimal_uint("patched: bob collected DAI", dai.balanceOf(bob), 18);
    }
}
