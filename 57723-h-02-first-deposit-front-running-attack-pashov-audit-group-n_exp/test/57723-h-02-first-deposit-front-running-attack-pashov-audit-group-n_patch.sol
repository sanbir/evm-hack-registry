// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Burve.mint() requires the
// first mint to be at least MIN_DEAD_SHARES (100) shares minted to the Burve contract
// itself, the fix Burve shipped for [H-02] (itos-finance/Burve commit 61419ff, PR #42).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// attack it runs.
import "../patch/src/test/57723-h-02-first-deposit-front-running-attack-pashov-audit-group-n.sol";

// Patch verification for finding 57723 (Burve first-deposit front-running / donation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/57723-h-02-first-deposit-front-running-attack-pashov-audit-group-n_exp.sol.
//
// Run offline: forge test --offline -vv
contract FirstDepositFrontrunPatchTest is Test {
    uint256 constant DEAD = 100; // Burve's MIN_DEAD_SHARES

    /// Seeds the dead shares the way the patched Burve demands: the first mint goes to
    /// the Burve contract itself, so nobody can ever burn those shares.
    function _seedDeadShares(Exploit e) internal {
        e.token0().mint(address(this), DEAD);
        e.token1().mint(address(this), DEAD);
        e.token0().approve(address(e.burve()), DEAD);
        e.token1().approve(address(e.burve()), DEAD);
        e.burve().mint(address(e.burve()), DEAD);
    }

    /// Same attack, patched Burve: Alice's 1-wei first mint to herself is refused, so she
    /// never holds the single share the inflation needs and the whole run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Burve burve = e.burve();
        MockERC20 t0 = e.token0();
        MockERC20 t1 = e.token1();

        vm.expectRevert(abi.encodeWithSelector(Burve.InsecureFirstMintAmount.selector, uint256(1)));
        e.run();

        // Nothing moved: both actors keep their 10e18 of each token, no shares exist.
        assertEq(t0.balanceOf(address(e.alice())), 10 ether, "alice token0 untouched");
        assertEq(t1.balanceOf(address(e.alice())), 10 ether, "alice token1 untouched");
        assertEq(t0.balanceOf(address(e.charlie())), 10 ether, "charlie token0 untouched");
        assertEq(t1.balanceOf(address(e.charlie())), 10 ether, "charlie token1 untouched");
        assertEq(burve.totalShares(), 0, "no shares minted");
        assertEq(burve.balanceOf(address(e.charlie())), 0, "charlie not diluted");
        assertEq(t0.balanceOf(address(burve)), 0, "vault holds nothing");
    }

    /// A first mint large enough but sent to an EOA/user instead of the vault is refused too.
    function test_patched_firstMintMustBeDeadShares() public {
        Exploit e = new Exploit();
        Actor alice = e.alice();
        vm.expectRevert(abi.encodeWithSelector(Burve.InsecureFirstMintRecipient.selector, address(alice)));
        alice.doMint(DEAD);
    }

    /// Honest flow: after the dead-share seed, a depositor mints at 1:1 and burns back
    /// exactly what they put in.
    function test_patched_honestMintAndBurnStillWork() public {
        Exploit e = new Exploit();
        Burve burve = e.burve();
        Actor charlie = e.charlie();
        _seedDeadShares(e);
        assertEq(burve.totalShares(), DEAD, "dead shares");
        assertEq(burve.balanceOf(address(burve)), DEAD, "dead shares held by the vault");

        charlie.doMint(2 ether);
        assertEq(burve.balanceOf(address(charlie)), 2 ether, "1:1 shares");

        charlie.doBurn(2 ether);
        assertEq(e.token0().balanceOf(address(charlie)), 10 ether, "token0 fully returned");
        assertEq(e.token1().balanceOf(address(charlie)), 10 ether, "token1 fully returned");
        assertEq(burve.totalShares(), DEAD, "only dead shares left");
    }

    /// Root cause, not just this transaction: even if the attacker seeds the dead shares
    /// and then replays the same mint-1 / donate-1e18 / victim-mints-2e18 / burn sequence,
    /// the donation now mostly accrues to the 100 dead shares. The attacker loses ~1e18 and
    /// the victim keeps ~all of their deposit.
    function test_patched_donationAttackUnprofitable() public {
        Exploit e = new Exploit();
        Burve burve = e.burve();
        MockERC20 t0 = e.token0();
        Actor alice = e.alice();
        Actor charlie = e.charlie();
        _seedDeadShares(e);

        uint256 aliceStart = t0.balanceOf(address(alice));
        alice.doMint(1);
        assertEq(burve.balanceOf(address(alice)), 1, "alice 1 share");
        alice.doDonate(1 ether);
        charlie.doMint(2 ether);
        uint256 charlieShares = burve.balanceOf(address(charlie));
        alice.doBurn(1);
        uint256 aliceEnd = t0.balanceOf(address(alice));

        uint256 charlieValue = (charlieShares * burve.totalNominalLiq()) / burve.totalShares();
        emit log_named_uint("charlie shares", charlieShares);
        emit log_named_uint("charlie redeemable token0", charlieValue);
        emit log_named_uint("alice token0 loss", aliceStart - aliceEnd);

        assertGt(charlieShares, 1, "victim no longer rounded to 1 share");
        assertLt(aliceEnd, aliceStart, "attacker loses money");
        assertGt(aliceStart - aliceEnd, 0.9 ether, "attacker loses most of the donation");
        assertGt(charlieValue, 1.99 ether, "victim keeps > 99.5% of 2e18");
    }
}
