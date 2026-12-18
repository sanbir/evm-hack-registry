// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {
    SinstakeZombieAttack,
    ATTACKER,
    ZOMBIE_WBNB_PAIR,
    SINSTAKE_ZOMBIE,
    ZOMBIE_TOKEN,
    WBNB_TOKEN,
    WBNB_OUT
} from "./SinstakeZombie_exp.sol";

// Patch verification for SinstakeNetworkZombie (June 2025, BSC).
//
// The fix (patch/fix.diff): distribute() caps the time-scaled `profit` at `dividendBalance_`
// before adding it to profitPerShare_. On the fork, lastPayout is ~718 days old, so the
// unpatched distribute() credits ~14x the drip pool and the excess is paid out of the other
// holders' deposited ZOMBIE. The patched runtime in patch/runtime/<address>.hex is the patched
// source (patch/src/...) compiled with the on-chain contract's exact compiler settings; it is
// built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-06-SinstakeZombie_exp --match-path test/SinstakeZombie_patch.sol -vv

interface IZombieErc20 {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

interface ISinstake {
    function buy(uint256 buyAmount) external returns (uint256);
    function sell(uint256 amountOfTokens) external;
    function withdraw() external;
    function myTokens() external view returns (uint256);
    function myDividends() external view returns (uint256);
    function dividendsOf(address) external view returns (uint256);
    function dividendBalance_() external view returns (uint256);
    function lastPayout() external view returns (uint256);
    function totalSupply() external view returns (uint256);
}

contract SinstakeZombiePatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x7314729d691fd074dbba03ca3c6ef3be61b31d34.hex";
    ISinstake constant POOL = ISinstake(SINSTAKE_ZOMBIE);
    IZombieErc20 constant ZOMBIE = IZombieErc20(ZOMBIE_TOKEN);
    IZombieErc20 constant WBNB = IZombieErc20(WBNB_TOKEN);

    function setUp() public {
        // Same fork and clock as test/SinstakeZombie_exp.sol.
        vm.createSelectFork("http://127.0.0.1:8546", 51_737_496);
        vm.roll(51_737_497);
        vm.warp(1_750_350_413);
        vm.label(SINSTAKE_ZOMBIE, "SinstakeNetworkZombie");
        vm.label(ZOMBIE_TOKEN, "ZOMBIE");
        vm.label(ZOMBIE_WBNB_PAIR, "ZOMBIE/WBNB pair");
    }

    function _applyPatch() internal {
        vm.etch(SINSTAKE_ZOMBIE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the unpatched contract is drained (same attack, same fork block and timestamp).
    function test_vulnerable_exploitDrainsPool() public {
        uint256 poolBefore = ZOMBIE.balanceOf(SINSTAKE_ZOMBIE);
        uint256 attackerBefore = WBNB.balanceOf(ATTACKER);
        SinstakeZombieAttack attack = _deployAttack();
        attack.execute();
        uint256 profit = WBNB.balanceOf(ATTACKER) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: attacker WBNB profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: Sinstake ZOMBIE before", poolBefore, 9);
        emit log_named_decimal_uint("vulnerable: Sinstake ZOMBIE after", ZOMBIE.balanceOf(SINSTAKE_ZOMBIE), 9);
        assertEq(profit, WBNB_OUT, "vulnerable contract pays the historical profit");
    }

    /// The patched contract: the same attack cannot repay its flash swap and reverts; nothing leaves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 poolBefore = ZOMBIE.balanceOf(SINSTAKE_ZOMBIE);
        uint256 attackerBefore = WBNB.balanceOf(ATTACKER);
        uint256 pairWbnbBefore = WBNB.balanceOf(ZOMBIE_WBNB_PAIR);

        SinstakeZombieAttack attack = _deployAttack();
        vm.expectRevert(bytes("SafeMath: subtraction overflow"));
        attack.execute();

        emit log_named_decimal_uint("patched: Sinstake ZOMBIE before", poolBefore, 9);
        emit log_named_decimal_uint("patched: Sinstake ZOMBIE after", ZOMBIE.balanceOf(SINSTAKE_ZOMBIE), 9);
        assertEq(ZOMBIE.balanceOf(SINSTAKE_ZOMBIE), poolBefore, "holders' ZOMBIE stays in the contract");
        assertEq(WBNB.balanceOf(ATTACKER), attackerBefore, "attacker gains no WBNB");
        assertEq(WBNB.balanceOf(ZOMBIE_WBNB_PAIR), pairWbnbBefore, "pair keeps its WBNB");
    }

    /// Why it reverts: run the attack's Sinstake steps directly with the same amounts (no flash
    /// swap) and measure what comes back. Patched, the loop returns less ZOMBIE than it put in.
    function test_patched_donateBuySellWithdrawLosesMoney() public {
        _applyPatch();
        uint256 donate = 10_000e9;
        uint256 buyAmt = 15_300e9;
        address user = makeAddr("looper");
        _fund(user, 30_000e9);

        uint256 start = ZOMBIE.balanceOf(user);
        uint256 poolBefore = ZOMBIE.balanceOf(SINSTAKE_ZOMBIE);
        vm.startPrank(user);
        ZOMBIE.approve(SINSTAKE_ZOMBIE, type(uint256).max);
        (bool ok,) = SINSTAKE_ZOMBIE.call(abi.encodeWithSignature("donatePool(uint256)", donate));
        assertTrue(ok);
        POOL.buy(buyAmt);
        assertEq(POOL.dividendBalance_(), 0, "the idle-gap drip empties the pool, and no more");
        POOL.sell(POOL.myTokens());
        POOL.withdraw();
        vm.stopPrank();
        uint256 end = ZOMBIE.balanceOf(user);

        emit log_named_decimal_uint("patched: looper ZOMBIE spent", start - end, 9);
        emit log_named_decimal_uint("patched: Sinstake ZOMBIE before", poolBefore, 9);
        emit log_named_decimal_uint("patched: Sinstake ZOMBIE after", ZOMBIE.balanceOf(SINSTAKE_ZOMBIE), 9);
        assertLt(end, start, "the loop loses money");
        assertGe(ZOMBIE.balanceOf(SINSTAKE_ZOMBIE), poolBefore, "the contract is not drained");
    }

    /// Normal operation is unchanged: a holder buys, the drip runs at 2%/day for a short
    /// interval (below the cap), and the holder can sell and withdraw.
    function test_patched_dripAndWithdrawStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        _fund(alice, 2_000e9);
        _fund(bob, 200e9);

        vm.startPrank(alice);
        ZOMBIE.approve(SINSTAKE_ZOMBIE, type(uint256).max);
        uint256 minted = POOL.buy(1_000e9);
        vm.stopPrank();
        assertEq(minted, 900e9, "10% entry fee");
        assertEq(POOL.lastPayout(), block.timestamp, "the backlog was settled");

        // One hour later bob buys; his buy runs distribute() for the 3,600 s since alice.
        uint256 poolD = POOL.dividendBalance_();
        uint256 aliceDivBefore = POOL.dividendsOf(alice);
        vm.warp(block.timestamp + 1 hours);
        vm.startPrank(bob);
        ZOMBIE.approve(SINSTAKE_ZOMBIE, type(uint256).max);
        POOL.buy(100e9);
        vm.stopPrank();
        uint256 expectedDrip = ((poolD + 8e9) * 2 / 100 / 1 days) * 1 hours;
        // dividendBalance_ = poolD + bob's 4/5 fee - the hourly drip (unchanged formula, cap inactive)
        assertEq(POOL.dividendBalance_(), poolD + 8e9 - expectedDrip, "short-interval drip is the original formula");
        assertGt(POOL.dividendsOf(alice), aliceDivBefore, "alice earned drip dividends");

        uint256 aliceBefore = ZOMBIE.balanceOf(alice);
        vm.startPrank(alice);
        POOL.sell(POOL.myTokens());
        uint256 owed = POOL.myDividends();
        POOL.withdraw();
        vm.stopPrank();
        assertGt(owed, 810e9, "sale value (90% of 900) plus dividends");
        assertGt(ZOMBIE.balanceOf(alice), aliceBefore, "alice received her ZOMBIE");
        emit log_named_decimal_uint("patched: alice withdrew (gross)", owed, 9);
    }

    /// The fork state already has code at this test's first CREATE address (the dump recorded the
    /// PoC's own deployment), so deploy the unchanged attack contract with CREATE2.
    function _deployAttack() internal returns (SinstakeZombieAttack) {
        return new SinstakeZombieAttack{salt: bytes32(uint256(1))}(ATTACKER);
    }

    function _fund(address who, uint256 amount) internal {
        // ZOMBIE is a reflection token; move real balance from the pair instead of writing storage.
        vm.prank(ZOMBIE_WBNB_PAIR);
        ZOMBIE.transfer(who, amount);
    }
}
