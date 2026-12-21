// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy: OnchainLOB.withdraw subtracts balances[msg.sender] before
// token.transfer. The Exploit and its run() are unchanged, including the
// require that the hook still observed 1000.
import "../patch/src/test/55173-potential-read-only-reentrancy-mixbytes-none-hanji-markdown.sol";

// Patch verification for finding 55173 (OnchainLOB.getTraderBalance).
// The control (the stale view on the original code) is the PoC's own test,
// test/55173-potential-read-only-reentrancy-mixbytes-none-hanji-markdown_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55173PatchTest is Test {
    uint256 internal constant STAKE = 1000 ether;

    /// Same run, patched book: the hook sees 0, so run()'s check that the view
    /// was still 1000 reverts and the desk keeps its 1000.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        HookToken token = e.token();
        CreditDesk desk = e.desk();

        assertEq(token.balanceOf(address(desk)), STAKE, "desk seeded");
        assertEq(token.balanceOf(address(e)), STAKE * 2, "trader seeded");

        vm.expectRevert(bytes("stale view"));
        e.run();

        assertEq(token.balanceOf(address(desk)), STAKE, "desk keeps 1000");
        assertEq(token.balanceOf(address(e)), STAKE * 2, "trader gained nothing");
        assertEq(token.balanceOf(address(e.lob())), 0, "book holds nothing");
        assertEq(e.lob().getTraderBalance(address(e)), 0, "no leftover credit");
        assertEq(e.seen(), 0, "seen rolled back");
        assertEq(e.stolen(), 0, "nothing stolen");
        emit log_named_uint("desk balance", token.balanceOf(address(desk)));
        emit log_named_uint("trader balance", token.balanceOf(address(e)));
    }

    /// An honest deposit and withdrawal still settles, and the hook observes the
    /// balance after the subtraction. A full withdrawal leaves the desk unpaid.
    function test_patched_withdrawUpdatesBalanceBeforeTransfer() public {
        HookToken token = new HookToken();
        OnchainLOB lob = new OnchainLOB(token, false);
        CreditDesk desk = new CreditDesk(token);
        token.mint(address(desk), STAKE);

        HookTrader trader = new HookTrader(token, lob, desk);
        token.setHook(address(trader));
        token.setCallbackFrom(address(lob), true);
        token.mint(address(trader), STAKE);

        trader.deposit(STAKE);
        assertEq(lob.getTraderBalance(address(trader)), STAKE, "deposited");
        assertEq(token.balanceOf(address(lob)), STAKE, "book holds deposit");
        assertEq(token.balanceOf(address(trader)), 0, "trader paid in");
        assertEq(trader.seen(), 0, "deposit does not notify");

        trader.withdraw(400 ether);
        assertEq(trader.seen(), 600 ether, "hook saw the remainder, not 1000");
        assertEq(trader.paid(), 0, "desk not asked");
        assertEq(lob.getTraderBalance(address(trader)), 600 ether, "credit left");
        assertEq(token.balanceOf(address(trader)), 400 ether, "400 received");
        assertEq(token.balanceOf(address(lob)), 600 ether, "book holds 600");
        assertEq(token.balanceOf(address(desk)), STAKE, "desk untouched");

        trader.setAskDesk(true);
        trader.withdraw(600 ether);
        assertEq(trader.seen(), 0, "hook saw 0 on a full withdrawal");
        assertEq(trader.paid(), 0, "desk paid 0");
        assertEq(token.balanceOf(address(desk)), STAKE, "desk keeps 1000");
        assertEq(token.balanceOf(address(trader)), STAKE, "only the withdrawal");
        assertEq(lob.getTraderBalance(address(trader)), 0, "credit cleared");
        assertEq(token.balanceOf(address(lob)), 0, "book empty");

        uint256 held = token.balanceOf(address(trader));
        vm.expectRevert(bytes("bal"));
        trader.withdraw(1);
        assertEq(token.balanceOf(address(trader)), held, "failed withdraw moves nothing");

        // The constructor flag no longer selects a late write.
        OnchainLOB early = new OnchainLOB(token, true);
        token.setCallbackFrom(address(early), true);
        HookTrader other = new HookTrader(token, early, desk);
        token.setHook(address(other));
        token.mint(address(other), STAKE);
        other.deposit(STAKE);
        other.setAskDesk(true);
        other.withdraw(STAKE);
        assertEq(other.seen(), 0, "cei=true hook saw 0");
        assertEq(other.paid(), 0, "cei=true desk paid 0");
        assertEq(token.balanceOf(address(desk)), STAKE, "desk still 1000");
        assertEq(token.balanceOf(address(other)), STAKE, "other received 1000");
        assertEq(early.getTraderBalance(address(other)), 0, "other credit cleared");

        emit log_named_uint("partial hook saw", 600 ether);
        emit log_named_uint("full hook saw", trader.seen());
        emit log_named_uint("desk paid", trader.paid());
    }
}

contract HookTrader {
    HookToken public token;
    OnchainLOB public lob;
    CreditDesk public desk;
    uint256 public seen;
    uint256 public paid;
    bool public askDesk;

    constructor(HookToken t, OnchainLOB l, CreditDesk d) {
        token = t;
        lob = l;
        desk = d;
    }

    function setAskDesk(bool on) external {
        askDesk = on;
    }

    function onLobPayout(uint256) external {
        require(msg.sender == address(token), "hook");
        seen = lob.getTraderBalance(address(this));
        if (askDesk) paid = desk.borrow(address(lob));
    }

    function deposit(uint256 amount) external {
        token.approve(address(lob), amount);
        lob.deposit(amount);
    }

    function withdraw(uint256 amount) external {
        lob.withdraw(amount);
    }
}
