// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RWIPStaking.burnTicket mints
// stRWIP at the current stRWIP/RWIP exchange rate (with OpenZeppelin's virtual share and
// asset) instead of 1:1, and RWIP held for unburned tickets is kept out of that rate.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/63676-h-01-strwip-is-always-minted-for-rwip-in-a-11-ratio-pashov-a.sol";

// Patch verification for finding 63676 (Aria: stRWIP always minted 1:1 for RWIP).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63676-h-01-strwip-is-always-minted-for-rwip-in-a-11-ratio-pashov-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63676PatchTest is Test {
    /// Same attack, patched staking: Bob's stake -> burnTicket -> unstake loop gets back
    /// what he put in (minus rounding dust), so the run's profit computation underflows and
    /// the whole run is rolled back. Replaying the same steps shows Alice keeps the rewards.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 rwip = e.rwip();
        StRWIP st = e.stRWIP();
        RWIPStaking staking = e.staking();

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        // Rolled back: nobody was paid anything.
        assertEq(rwip.balanceOf(address(e)), 0, "bob has nothing");
        assertEq(e.bobProfit(), 0, "no profit recorded");

        // Replay the exploit's steps one by one on the patched code.
        Staker alice = e.alice();
        rwip.mint(address(alice), 1000e18);
        alice.approve(rwip, address(staking), type(uint256).max);
        alice.burn(staking, alice.stake(staking, 1000e18));
        assertEq(st.balanceOf(address(alice)), 1000e18, "first staker: 1:1");

        rwip.mint(address(staking), 500e18); // rewards

        rwip.mint(address(this), 1000e18);
        rwip.approve(address(staking), type(uint256).max);
        for (uint256 i = 0; i < 5; i++) {
            uint256 tid = staking.stake(rwip.balanceOf(address(this)));
            staking.burnTicket(tid);
            staking.unstake(st.balanceOf(address(this)));
        }
        uint256 bobFinal = rwip.balanceOf(address(this));
        assertLe(bobFinal, 1000e18, "bob gains nothing");
        assertGe(bobFinal, 1000e18 - 10, "bob loses only rounding dust");

        alice.unstake(staking, st.balanceOf(address(alice)));
        uint256 aliceFinal = rwip.balanceOf(address(alice));
        assertGe(aliceFinal, 1500e18, "alice keeps all 500 rewards");
        console2.log("bob final (wei)", bobFinal);
        console2.log("alice final (wei)", aliceFinal);
    }

    /// Honest flows still work: a later staker gets shares at the current rate and redeems
    /// the same RWIP; a ticket that is not yet burned cannot be redeemed by share holders.
    function test_patched_stakeBurnUnstakeAtExchangeRate() public {
        MockERC20 rwip = new MockERC20("RWIP", "RWIP");
        StRWIP st = new StRWIP();
        RWIPStaking staking = new RWIPStaking(rwip, st);
        st.setMinter(address(staking));
        Staker alice = new Staker();
        Staker carol = new Staker();
        rwip.mint(address(alice), 1000e18);
        rwip.mint(address(carol), 300e18);
        alice.approve(rwip, address(staking), type(uint256).max);
        carol.approve(rwip, address(staking), type(uint256).max);

        alice.burn(staking, alice.stake(staking, 1000e18));
        assertEq(st.balanceOf(address(alice)), 1000e18, "alice 1000 stRWIP");
        rwip.mint(address(staking), 500e18); // rate 1.5 RWIP per stRWIP

        // Carol stakes 300 at rate 1.5 -> ~200 stRWIP.
        uint256 carolTicket = carol.stake(staking, 300e18);
        assertEq(staking.pendingTicketRWIP(), 300e18, "ticket pending");
        carol.burn(staking, carolTicket);
        assertEq(staking.pendingTicketRWIP(), 0, "ticket burned");
        assertApproxEqAbs(st.balanceOf(address(carol)), 200e18, 1e9, "carol ~200 stRWIP");

        // A pending ticket does not raise the rate share holders redeem at.
        rwip.mint(address(this), 600e18);
        rwip.approve(address(staking), type(uint256).max);
        uint256 myTicket = staking.stake(600e18);

        carol.unstake(staking, st.balanceOf(address(carol)));
        assertApproxEqAbs(rwip.balanceOf(address(carol)), 300e18, 1e9, "carol gets her 300 back");
        alice.unstake(staking, st.balanceOf(address(alice)));
        assertApproxEqAbs(rwip.balanceOf(address(alice)), 1500e18, 1e9, "alice gets 1000 + 500 rewards");

        // The pending ticket's 600 RWIP is still there for its owner.
        staking.burnTicket(myTicket);
        staking.unstake(st.balanceOf(address(this)));
        assertApproxEqAbs(rwip.balanceOf(address(this)), 600e18, 1e9, "ticket owner gets 600 back");
        console2.log("carol", rwip.balanceOf(address(carol)));
        console2.log("alice", rwip.balanceOf(address(alice)));
    }
}
