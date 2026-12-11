// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ArbBot.execute() now
// requires msg.sender to be the bot's operator (OPERATOR), the same kind of caller
// check privilegedSweep() already has. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/2026-07-UnprotectedArbBot.sol";

// Patch verification for UnprotectedArbBot (Base, 2026-07).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/2026-07-UnprotectedArbBot_exp.sol.
//
// Run (local, no fork): cd 2026-07-UnprotectedArbBot_exp && forge test --offline -vv
contract UnprotectedArbBotPatchTest is Test {
    uint256 constant AMT = 16623029776956898128; // 16.623029776956898128 WETH
    address constant OPERATOR = 0x0000000000000000000000000000000000000b07; // patched ArbBot's operator

    /// Same attack, patched bot: execute() rejects the Exploit as caller, so the
    /// owner's pre-granted WETH stays where it is.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        WETH9 weth = e.weth();
        address ownerWallet = address(e.owner());
        address bot = address(e.bot());
        assertEq(weth.balanceOf(ownerWallet), AMT, "setup: owner holds the WETH");
        assertEq(weth.allowance(ownerWallet, bot), type(uint256).max, "setup: allowance pre-granted");

        vm.expectRevert(bytes("not operator"));
        e.run();

        emit log_named_decimal_uint("owner WETH after attack", weth.balanceOf(ownerWallet), 18);
        emit log_named_decimal_uint("attacker WETH profit", weth.balanceOf(address(e)), 18);
        assertEq(weth.balanceOf(ownerWallet), AMT, "owner keeps all 16.623 WETH");
        assertEq(weth.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(weth.balanceOf(bot), 0, "nothing parked in the bot");
        assertEq(e.profit(), 0, "no profit recorded");
    }

    /// A stranger calling execute() directly (not through the Exploit) is refused too.
    function test_patched_strangerCannotForward() public {
        WETH9 weth = new WETH9();
        ArbBot bot = new ArbBot();
        weth.mint(OPERATOR, 5 ether);
        vm.prank(OPERATOR);
        weth.approve(address(bot), type(uint256).max);

        address stranger = makeAddr("stranger");
        bytes memory pull = abi.encodeWithSelector(IERC20.transferFrom.selector, OPERATOR, address(bot), 5 ether);
        vm.prank(stranger);
        vm.expectRevert(bytes("not operator"));
        bot.execute(address(weth), pull, address(weth));
        assertEq(weth.balanceOf(OPERATOR), 5 ether, "operator funds untouched");
        assertEq(weth.balanceOf(stranger), 0, "stranger got nothing");
    }

    /// The bot still works for its operator: execute() runs the forwarded call and
    /// sweeps the resulting token balance back to the operator.
    function test_patched_operatorCanStillExecute() public {
        WETH9 weth = new WETH9();
        ArbBot bot = new ArbBot();
        weth.mint(OPERATOR, 5 ether);
        vm.prank(OPERATOR);
        weth.approve(address(bot), type(uint256).max);

        // The operator has the bot pull 2 WETH of its own funds and sweep the bot's
        // balance back (a round trip through the bot, as an arb leg would do).
        bytes memory pull = abi.encodeWithSelector(IERC20.transferFrom.selector, OPERATOR, address(bot), 2 ether);
        vm.prank(OPERATOR);
        bot.execute(address(weth), pull, address(weth));
        assertEq(weth.balanceOf(OPERATOR), 5 ether, "operator gets its WETH back");
        assertEq(weth.balanceOf(address(bot)), 0, "bot swept clean");
        assertEq(weth.allowance(OPERATOR, address(bot)), type(uint256).max, "max allowance not spent down");

        // A forwarded call that fails still bubbles up as before.
        bytes memory tooMuch = abi.encodeWithSelector(IERC20.transferFrom.selector, OPERATOR, address(bot), 6 ether);
        vm.prank(OPERATOR);
        vm.expectRevert(bytes("forwarded call failed"));
        bot.execute(address(weth), tooMuch, address(weth));
    }
}
