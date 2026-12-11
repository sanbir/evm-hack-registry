// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the adapter's view
// calculateAmountToTransferWithYield becomes the Bob-only, state-changing
// processRedemption, which deletes the redeemer's `_userWstETH` after computing
// the payout; SablierBob.redeem calls it. This is Sablier's fix (lockup commit
// e7b4f7f). Everything else, including the Exploit, is byte-for-byte the PoC.
import "../patch/src/test/65582-adapter-vault-userwsteth-not-cleared-after-redemption-enabl.sol";

// Patch verification for finding 65582 (stale `_userWstETH` after redeem).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65582-adapter-vault-userwsteth-not-cleared-after-redemption-enabl_exp.sol.
//
// Run offline: forge test --offline -vv
contract Sablier65582PatchTest is Test {
    uint128 constant DEPOSIT = 100 ether;

    /// Same attack, patched code: A's first redeem now clears its attribution, so the
    /// PoC's `require(... == DEPOSIT, "BUG: _userWstETH not cleared")` fails and the
    /// whole run reverts. Nobody's WETH moves.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockWETH weth = exploit.weth();
        SablierBob bob = exploit.bob();
        Party attackerB = exploit.attackerB();
        Party victim = exploit.victim();

        vm.expectRevert(bytes("BUG: _userWstETH not cleared"));
        exploit.run();

        // Rolled back: every depositor still holds its own 100 WETH, Bob holds none.
        assertEq(weth.balanceOf(address(exploit)), DEPOSIT, "attacker A: no gain");
        assertEq(weth.balanceOf(address(attackerB)), DEPOSIT, "attacker B unchanged");
        assertEq(weth.balanceOf(address(victim)), DEPOSIT, "victim keeps 100 WETH");
        assertEq(weth.balanceOf(address(bob)), 0, "nothing in Bob");
    }

    /// The same attack sequence driven step by step without the PoC's bug assertion:
    /// redeem from A, move B's shares to A, redeem from A again, then the victim
    /// redeems. With the fix the two attacker addresses get exactly their fair 2/3
    /// (220 WETH) and the victim is paid its 110 WETH.
    function test_patched_dualAddressAttackGetsOnlyFairShare() public {
        (MockWETH weth, SablierLidoAdapter adapter, BobVaultShare share, SablierBob bob) = _deploy();
        Party a = new Party();
        Party b = new Party();
        Party c = new Party();
        _enter(weth, bob, a);
        _enter(weth, bob, b);
        _enter(weth, bob, c);
        bob.unstakeTokensViaAdapter(330 ether); // 300 deposited + 30 yield

        bob.redeem(address(a));
        assertEq(weth.balanceOf(address(a)), 110 ether, "A first redeem: 110");
        assertEq(adapter.getYieldBearingTokenBalanceFor(1, address(a)), 0, "A attribution cleared");
        assertEq(adapter.getTotalYieldBearingTokenBalance(1), 300 ether, "vault total kept as denominator");

        b.transferShares(share, address(a));
        assertEq(adapter.getYieldBearingTokenBalanceFor(1, address(a)), DEPOSIT, "A holds only B's 100");

        bob.redeem(address(a));
        assertEq(weth.balanceOf(address(a)), 220 ether, "A+B get their fair 220, not 330");

        bob.redeem(address(c));
        assertEq(weth.balanceOf(address(c)), 110 ether, "victim paid its 110");
        assertEq(weth.balanceOf(address(bob)), 0, "Bob paid out exactly 330");
        assertEq(share.balanceOf(address(c)), 0, "victim shares burned");
    }

    /// Honest flow: three depositors each redeem their proportional share (with yield),
    /// a second redeem has no shares to redeem, and only Bob may call processRedemption.
    function test_patched_redeemPaysProportionalShares() public {
        (MockWETH weth, SablierLidoAdapter adapter,, SablierBob bob) = _deploy();
        Party a = new Party();
        Party b = new Party();
        Party c = new Party();
        _enter(weth, bob, a);
        _enter(weth, bob, b);
        _enter(weth, bob, c);
        bob.unstakeTokensViaAdapter(330 ether);

        vm.expectRevert(bytes("only bob"));
        adapter.processRedemption(1, address(a), uint128(DEPOSIT));

        assertEq(bob.redeem(address(a)), 110 ether, "A paid 110");
        assertEq(bob.redeem(address(b)), 110 ether, "B paid 110");
        assertEq(bob.redeem(address(c)), 110 ether, "C paid 110");
        assertEq(weth.balanceOf(address(bob)), 0, "Bob fully paid out");
        assertEq(adapter.getYieldBearingTokenBalanceFor(1, address(c)), 0, "C attribution cleared");

        vm.expectRevert(bytes("no shares"));
        bob.redeem(address(a));
    }

    function _deploy()
        internal
        returns (MockWETH weth, SablierLidoAdapter adapter, BobVaultShare share, SablierBob bob)
    {
        weth = new MockWETH();
        adapter = new SablierLidoAdapter(weth);
        share = new BobVaultShare();
        bob = new SablierBob(weth, adapter, share);
        adapter.setSablierBob(address(bob));
        share.setSablierBob(address(bob));
    }

    function _enter(MockWETH weth, SablierBob bob, Party p) internal {
        weth.mint(address(p), DEPOSIT);
        p.approve(weth, address(bob), DEPOSIT);
        bob.enter(address(p), DEPOSIT);
    }
}
