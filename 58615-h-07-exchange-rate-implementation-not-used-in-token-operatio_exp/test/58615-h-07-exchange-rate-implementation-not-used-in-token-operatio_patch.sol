// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakingManager.stake() mints
// HYPEToKHYPE(msg.value), StakingManager.withdraw() pays kHYPEToHYPE(kAmount), and
// getExchangeRatio() returns 1e18 while no kHYPE exists (as Kinetiq ships it). Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58615-h-07-exchange-rate-implementation-not-used-in-token-operatio.sol";

// Patch verification for finding 58615 (Kinetiq H-07, exchange rate not used in token operations).
// The control (the 1:1 redeem overpays on the original code) is the PoC's own test,
// test/58615-h-07-exchange-rate-implementation-not-used-in-token-operatio_exp.sol.
//
// Run offline: forge test --offline -vv
contract KinetiqExchangeRatePatchTest is Test {
    /// Same run, patched StakingManager: after the 10 HYPE slash, redeeming 100 kHYPE pays the
    /// fair 90 HYPE, so the exploit's check that it was paid 100 (1:1) fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StakingManager manager = e.manager();
        User user = e.user();
        KHYPE k = e.kHYPE();

        vm.expectRevert(bytes("paid 1:1"));
        e.run{value: 120 ether}();

        // The run was rolled back: no HYPE left the manager, the user holds nothing.
        assertEq(address(manager).balance, 0, "manager untouched");
        assertEq(address(user).balance, 0, "user got nothing");
        assertEq(e.protocolLoss(), 0, "no loss recorded");

        // The same sequence step by step: the redeem now pays exactly kHYPEToHYPE.
        user.doStake{value: 100 ether}();
        assertEq(k.balanceOf(address(user)), 100 ether, "first stake 1:1 at ratio 1.0");
        manager.seedLiquidity{value: 20 ether}();
        e.vm().reportSlash(10 ether);
        assertEq(manager.getExchangeRatio(), 0.9e18, "ratio 0.9 after slash");
        user.doWithdraw(100 ether);
        assertEq(address(user).balance, 90 ether, "paid the fair 90 HYPE, not 100");
        assertEq(address(manager).balance, 30 ether, "manager keeps the other 30 (no 10 HYPE overpay)");
        assertEq(k.totalSupply(), 0, "all kHYPE burned");
        console2.log("patched redeem of 100 kHYPE after a 10 HYPE slash pays");
        console2.log(address(user).balance);
    }

    /// Honest stakers: the first stake mints 1:1, a later stake after rewards mints at the
    /// ratio, and each staker redeems exactly the HYPE their kHYPE is worth.
    function test_patched_stakeAndRedeemAtExchangeRatio() public {
        KHYPE k = new KHYPE();
        ValidatorManager vmgr = new ValidatorManager();
        StakingManager manager = new StakingManager(k, vmgr);
        User alice = new User(manager, k);
        User bob = new User(manager, k);

        alice.doStake{value: 100 ether}();
        assertEq(k.balanceOf(address(alice)), 100 ether, "no supply yet: 1:1");
        assertEq(manager.getExchangeRatio(), 1e18, "ratio 1.0");

        // 10 HYPE of rewards accrue (the HYPE arrives in the manager).
        vmgr.reportReward(10 ether);
        manager.seedLiquidity{value: 10 ether}();
        assertEq(manager.getExchangeRatio(), 1.1e18, "ratio 1.1 after rewards");

        // Bob stakes 110 HYPE at 1.1 and gets 100 kHYPE; the ratio does not move.
        bob.doStake{value: 110 ether}();
        assertEq(k.balanceOf(address(bob)), 100 ether, "110 HYPE / 1.1 = 100 kHYPE");
        assertEq(manager.getExchangeRatio(), 1.1e18, "stake does not dilute");

        // Both redeem 110 HYPE: Alice gets her rewards, Bob gets back what he paid.
        alice.doWithdraw(100 ether);
        assertEq(address(alice).balance, 110 ether, "alice: 100 kHYPE = 110 HYPE");
        bob.doWithdraw(100 ether);
        assertEq(address(bob).balance, 110 ether, "bob: 100 kHYPE = 110 HYPE");
        assertEq(address(manager).balance, 0, "everything paid out, nothing left over or missing");
        assertEq(k.totalSupply(), 0, "all kHYPE burned");
    }

    /// A stake after a slash mints more kHYPE, so a new staker neither gains nor loses.
    function test_patched_stakeAfterSlashIsFair() public {
        KHYPE k = new KHYPE();
        ValidatorManager vmgr = new ValidatorManager();
        StakingManager manager = new StakingManager(k, vmgr);
        User alice = new User(manager, k);
        User bob = new User(manager, k);

        alice.doStake{value: 100 ether}();
        vmgr.reportSlash(10 ether);
        // The slashed 10 HYPE has left the protocol: the manager holds 90 for 100 kHYPE.
        vm.prank(address(manager));
        (bool ok,) = address(0xdead).call{value: 10 ether}("");
        assertTrue(ok, "slash");

        bob.doStake{value: 90 ether}();
        assertEq(k.balanceOf(address(bob)), 100 ether, "90 HYPE / 0.9 = 100 kHYPE");

        bob.doWithdraw(100 ether);
        assertEq(address(bob).balance, 90 ether, "bob gets back his 90");
        alice.doWithdraw(100 ether);
        assertEq(address(alice).balance, 90 ether, "alice bears the slash: 90");
        assertEq(address(manager).balance, 0, "manager solvent to the wei");
    }

    receive() external payable {}
}
