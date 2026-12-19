// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched SushiXSwap: a zero amount and zero shares load bento.balanceOf, the
// assignment Sushi ships in ACTION_DST_WITHDRAW_OR_TRANSFER_FROM_BENTOBOX.
// Exploit is unchanged, including the checks that the recipient was paid 0.
import {
    Exploit,
    Asset,
    BentoBox,
    SushiXSwap
} from "../patch/src/test/19616-wrong-balance-checked-before-withdrawal-sigmaprime-none-sush.sol";

// The control (the zero shortcut leaves the shares on the original code) is
// test/19616-wrong-balance-checked-before-withdrawal-sigmaprime-none-sush_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding19616PatchTest is Test {
    address internal constant VICTIM = address(0xBEEF);

    /// Same run, patched cook: the zero shortcut pays the recipient, so the
    /// exploit's check that they received 0 reverts and the later steal never runs.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("user got nothing"));
        e.run();

        assertEq(e.token().balanceOf(address(e)), 0, "attacker holds nothing");
        assertEq(e.token().balanceOf(VICTIM), 0, "rolled-back recipient balance");
        assertEq(e.bento().balanceOf(address(e.token()), address(e.swap())), 0, "no shares left stranded");

        // The same two cooks, without the checks that assume the user was paid 0.
        e.bento().credit(address(e.token()), address(e.swap()), 1000);
        bytes memory sweep = abi.encode(address(e.token()), VICTIM, uint256(0), uint256(0));
        e.swap().cook(e.swap().ACTION_DST_WITHDRAW_FROM_BENTOBOX(), sweep);
        assertEq(e.token().balanceOf(VICTIM), 1000, "recipient received the bento balance");
        assertEq(e.bento().balanceOf(address(e.token()), address(e.swap())), 0, "box emptied to the recipient");
        assertEq(e.swap().lastAmount(), 0, "amount stayed 0");
        assertEq(e.swap().lastShares(), 1000, "shares loaded from the box");

        bytes memory steal = abi.encode(address(e.token()), address(e), uint256(1000), uint256(0));
        SushiXSwap swap = e.swap();
        uint8 action = swap.ACTION_DST_WITHDRAW_FROM_BENTOBOX();
        vm.expectRevert(bytes("box"));
        swap.cook(action, steal);
        assertEq(e.token().balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(e.token().balanceOf(VICTIM), 1000, "recipient keeps the shares");

        console2.log("patched recipient");
        console2.log(e.token().balanceOf(VICTIM));
        console2.log("patched attacker");
        console2.log(e.token().balanceOf(address(e)));
    }

    /// A zero cook pays the BentoBox balance, not tokens sitting in the wallet.
    /// An explicit amount and an explicit share amount still withdraw exactly that.
    function test_patched_zeroShortcutPaysBentoBalance() public {
        Asset token = new Asset();
        BentoBox bento = new BentoBox();
        SushiXSwap swap = new SushiXSwap(bento);
        address user = address(0xA11CE);

        token.mint(address(swap), 7);
        bento.credit(address(token), address(swap), 1000);
        bytes memory sweep = abi.encode(address(token), user, uint256(0), uint256(0));
        swap.cook(swap.ACTION_DST_WITHDRAW_FROM_BENTOBOX(), sweep);
        assertEq(token.balanceOf(user), 1000, "user received the box balance");
        assertEq(token.balanceOf(address(swap)), 7, "wallet tokens were not the amount");
        assertEq(bento.balanceOf(address(token), address(swap)), 0, "box cleared");
        assertEq(swap.lastAmount(), 0, "amount unchanged");
        assertEq(swap.lastShares(), 1000, "shares set from the box");

        bento.credit(address(token), address(swap), 1000);
        bytes memory byAmount = abi.encode(address(token), user, uint256(400), uint256(0));
        swap.cook(swap.ACTION_DST_WITHDRAW_FROM_BENTOBOX(), byAmount);
        assertEq(token.balanceOf(user), 1400, "explicit amount paid 400");
        assertEq(bento.balanceOf(address(token), address(swap)), 600, "600 shares remain");
        assertEq(swap.lastAmount(), 400, "recorded amount");
        assertEq(swap.lastShares(), 0, "shares left at 0");
        assertEq(token.balanceOf(address(swap)), 7, "wallet still untouched");

        bytes memory byShares = abi.encode(address(token), user, uint256(0), uint256(250));
        swap.cook(swap.ACTION_DST_WITHDRAW_FROM_BENTOBOX(), byShares);
        assertEq(token.balanceOf(user), 1650, "explicit shares paid 250");
        assertEq(bento.balanceOf(address(token), address(swap)), 350, "350 shares remain");
        assertEq(swap.lastAmount(), 0, "amount stayed 0");
        assertEq(swap.lastShares(), 250, "caller shares kept");

        swap.cook(swap.ACTION_DST_WITHDRAW_FROM_BENTOBOX(), sweep);
        assertEq(token.balanceOf(user), 2000, "remainder swept from the box");
        assertEq(bento.balanceOf(address(token), address(swap)), 0, "box empty");
        assertEq(swap.lastShares(), 350, "remainder was the box balance");
        assertEq(token.balanceOf(address(swap)), 7, "wallet still 7");

        console2.log("patched user");
        console2.log(token.balanceOf(user));
        console2.log("patched wallet");
        console2.log(token.balanceOf(address(swap)));
    }
}
