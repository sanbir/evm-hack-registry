// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./BankrollStackPlus_exp.sol";

// Patch verification for the Bankroll Network Stack Plus (June 2025) forced-buy exploit.
//
// The fix (patch/fix.diff): buyFor() pulls the LINK from msg.sender instead of from
// _customerAddress (the tokens still go to _customerAddress). The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// The attack is the PoC's own BankrollStackPlusAttack (imported from test/BankrollStackPlus_exp.sol):
// same constructor arguments, same flash capital, same execute() call.
//
// Run: _shared/run_poc.sh 2025-06-BankrollStackPlus_exp --match-path test/BankrollStackPlus_patch.sol -vv

interface IBankrollStackPlusFull {
    function buy(uint256 buyAmount) external returns (uint256);
    function buyFor(address customer, uint256 buyAmount) external returns (uint256);
    function balanceOf(address customer) external view returns (uint256);
    function dividendsOf(address customer) external view returns (uint256);
    function sell(uint256 amountOfTokens) external;
    function withdraw() external;
}

contract BankrollStackPlusPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x7b3611b0affc27d212a68293831d3b55354b802f.hex";
    IBankrollStackPlusFull constant BANKROLL = IBankrollStackPlusFull(BANKROLL_STACK_PLUS);
    IERC20 constant LINK = IERC20(LINK_TOKEN);

    address[6] internal victims = [
        0x24DD493Af24Abc8E1c27A1592E4CCfa55D4aA4bD,
        0x52ecc67bcaFF974728160EAcB70eED1945D1C94F,
        0x6bfe931216d69AA1884FC76192490db5b0f82660,
        0xD039424B9aA1833859c2a8338902853B1FC32203,
        0xf22a6502a60B0758A5d7d702990e88086Ea14C9B,
        0xF6D44482c95190cAeBb37b31CaF57cf6b5315Bd1
    ];

    uint256[6] internal amounts = [
        88_296987564707074262,
        7_600000000000000000,
        547_016590000000000000,
        725278500000000000,
        39_500000000000000000,
        135_883166404073800795
    ];

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 22_734_354);
        vm.label(BANKROLL_STACK_PLUS, "BankrollNetworkStackPlus");
        vm.label(LINK_TOKEN, "LINK");
        vm.label(UNISWAP_V4_POOL_MANAGER, "Uniswap V4 PoolManager");
    }

    function _applyPatch() internal {
        vm.etch(BANKROLL_STACK_PLUS, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Same setup as testExploit(): deploy the PoC's attack contract and hand it the flash LINK.
    /// CREATE2 with a fixed salt: the fork state already has code at this test contract's first
    /// CREATE address (the original testExploit() hits CreateCollision there).
    function _deployAttack() internal returns (BankrollStackPlusAttack attack) {
        attack = new BankrollStackPlusAttack{salt: keccak256("bankroll-stack-plus-patch")}(ATTACKER, victims, amounts);
        vm.prank(UNISWAP_V4_POOL_MANAGER);
        LINK.transfer(address(attack), FLASH_LINK_AMOUNT);
    }

    function _victimBalances() internal view returns (uint256[6] memory bals) {
        for (uint256 i; i < 6; ++i) bals[i] = LINK.balanceOf(victims[i]);
    }

    function _fund(address who, uint256 amount) internal {
        vm.prank(UNISWAP_V4_POOL_MANAGER);
        LINK.transfer(who, amount);
    }

    /// Control: on the original code the forced buys pull the victims' LINK and the attacker profits.
    function test_vulnerable_forcedBuysDrainVictims() public {
        uint256[6] memory before = _victimBalances();
        uint256 attackerBefore = LINK.balanceOf(ATTACKER);
        BankrollStackPlusAttack attack = _deployAttack();
        attack.execute();

        uint256 profit = LINK.balanceOf(ATTACKER) - attackerBefore;
        uint256 pulled;
        for (uint256 i; i < 6; ++i) {
            assertEq(LINK.balanceOf(victims[i]), before[i] - amounts[i], "victim LINK pulled by a third party");
            pulled += amounts[i];
        }
        emit log_named_decimal_uint("vulnerable: attacker LINK profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: victims' LINK pulled", pulled, 18);
        assertGt(profit, 900 ether, "vulnerable Bankroll is exploited");
    }

    /// The patched contract: the first forced buyFor() must be paid by the attack contract, which
    /// spent all its LINK on its own buy, so execute() reverts and nobody loses anything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256[6] memory before = _victimBalances();
        uint256 attackerBefore = LINK.balanceOf(ATTACKER);
        uint256 bankrollBefore = LINK.balanceOf(BANKROLL_STACK_PLUS);
        BankrollStackPlusAttack attack = _deployAttack();

        vm.expectRevert(bytes(""));
        attack.execute();

        for (uint256 i; i < 6; ++i) {
            assertEq(LINK.balanceOf(victims[i]), before[i], "victim keeps its LINK");
        }
        assertEq(LINK.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
        assertEq(LINK.balanceOf(BANKROLL_STACK_PLUS), bankrollBefore, "Bankroll LINK unchanged");
        assertEq(BANKROLL.balanceOf(address(attack)), 0, "no tokens booked for the attacker");
        emit log_named_decimal_uint("patched: attacker LINK profit", LINK.balanceOf(ATTACKER) - attackerBefore, 18);
        emit log_named_decimal_uint("patched: Bankroll LINK (unchanged)", LINK.balanceOf(BANKROLL_STACK_PLUS), 18);
    }

    /// The patch keeps buy() and gifting a buy working, and stops spending other people's allowances.
    function test_patched_buyAndBuyForStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        address mallory = makeAddr("mallory");
        _fund(alice, 20 ether);
        uint256 bankrollBefore = LINK.balanceOf(BANKROLL_STACK_PLUS);

        vm.startPrank(alice);
        LINK.approve(BANKROLL_STACK_PLUS, type(uint256).max);
        // buy(): 10 LINK in, 10% entry fee -> 9 tokens for alice
        BANKROLL.buy(10 ether);
        assertEq(BANKROLL.balanceOf(alice), 9 ether, "buy() credits alice");
        // buyFor(): alice pays, bob gets the tokens
        BANKROLL.buyFor(bob, 10 ether);
        assertEq(BANKROLL.balanceOf(bob), 9 ether, "buyFor() credits bob");
        vm.stopPrank();
        assertEq(LINK.balanceOf(alice), 0, "alice paid both buys");
        assertEq(LINK.balanceOf(BANKROLL_STACK_PLUS), bankrollBefore + 20 ether, "pool received 20 LINK");

        // A third party can no longer make a buy paid from a real victim's standing allowance.
        address victim = victims[2];
        uint256 victimBefore = LINK.balanceOf(victim);
        assertGe(LINK.allowance(victim, BANKROLL_STACK_PLUS), amounts[2], "victim still has an open allowance");
        vm.prank(mallory);
        vm.expectRevert(bytes(""));
        BANKROLL.buyFor(victim, amounts[2]);
        assertEq(LINK.balanceOf(victim), victimBefore, "victim's LINK untouched");

        // Bob can sell and withdraw what alice bought him.
        vm.startPrank(bob);
        BANKROLL.sell(9 ether);
        uint256 owed = BANKROLL.dividendsOf(bob);
        BANKROLL.withdraw();
        vm.stopPrank();
        assertEq(LINK.balanceOf(bob), owed, "bob withdraws his proceeds");
        assertGe(owed, 8.1 ether, "at least 9 tokens minus the 10% exit fee");
        emit log_named_decimal_uint("patched: bob withdraws", owed, 18);
    }
}
