// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PLP.transfer calls the pool's
// onPLPTransfer hook before moving balances, and the hook checkpoints both sides (banks the
// pending reward, then sets usrRwdIndexQ128 to rewardsPerLPQ128). deposit checkpoints before
// it mints, pending includes the banked amount, claim pays it out. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57736-c-02-plp-transfer-or-balance-updates-do-not-update-reward-in.sol";

// Patch verification for finding 57736 (PLP transfer does not update the reward index).
// The control (the recipient takes the holder's 100 RWD on the original code) is the PoC's own
// test, test/57736-c-02-plp-transfer-or-balance-updates-do-not-update-reward-in_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57736PatchTest is Test {
    uint256 internal constant STAKE = 100 ether;

    /// Same Exploit, same run(), patched contracts. The holder's 100 RWD is banked at the
    /// transfer, so the run's check that the holder is owed 0 fails and everything rolls back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken reward = e.reward();
        Holder victim = e.victim();

        vm.expectRevert(bytes("victim reward"));
        e.run();

        assertEq(e.stolen(), 0, "recipient claimed nothing");
        assertEq(reward.balanceOf(address(e)), 0, "recipient holds no RWD");
        assertEq(reward.balanceOf(address(victim)), 0, "run rolled back");

        // The same steps without the exploit's final requires: the recipient (this test)
        // gets 0 and the holder still gets its 100 RWD after the transfer.
        LiquidityFacet pool = e.pool();
        PLP plp = e.plp();
        pool.deposit(address(victim), STAKE);
        reward.mint(address(pool), STAKE);
        pool.accrue(address(reward), pool.Q128());
        victim.send(plp, address(this), STAKE);

        uint256 holderPending = pool.pending(address(reward), address(victim));
        uint256 recipientPending = pool.pending(address(reward), address(this));
        assertEq(holderPending, STAKE, "holder still owed 100 after the transfer");
        assertEq(recipientPending, 0, "recipient owed 0");

        uint256 toRecipient = pool.claim(address(reward));
        uint256 toHolder = victim.claim(pool, address(reward));
        assertEq(toRecipient, 0, "recipient paid 0");
        assertEq(toHolder, STAKE, "holder paid 100");
        assertEq(reward.balanceOf(address(this)), 0, "recipient RWD");
        assertEq(reward.balanceOf(address(victim)), STAKE, "holder RWD");
        assertEq(plp.balanceOf(address(this)), STAKE, "PLP did move");
        console2.log("holder paid", toHolder);
        console2.log("recipient paid", toRecipient);
    }

    /// Honest flows on the patched pool: rewards accrue to whoever held the PLP while the index
    /// moved, across a partial transfer, a second deposit and repeated claims.
    function test_patched_rewardsFollowPlpBalances() public {
        RewardToken reward = new RewardToken();
        PLP plp = new PLP();
        LiquidityFacet pool = new LiquidityFacet(address(plp), reward);
        Holder alice = new Holder();
        Holder bob = new Holder();
        uint256 q = pool.Q128();
        reward.mint(address(pool), 1000 ether);

        // Alice deposits 100 PLP at index 0; the index moves by 1 RWD per PLP.
        pool.deposit(address(alice), 100 ether);
        pool.accrue(address(reward), q);
        assertEq(pool.pending(address(reward), address(alice)), 100 ether, "alice earned 100");

        // Alice sends 40 PLP to Bob. Her 100 earned stays hers; Bob starts at 0.
        alice.send(plp, address(bob), 40 ether);
        assertEq(pool.pending(address(reward), address(alice)), 100 ether, "alice keeps 100");
        assertEq(pool.pending(address(reward), address(bob)), 0, "bob starts at 0");

        // The index moves by 1 RWD per PLP again: Alice earns 60 on 60 PLP, Bob 40 on 40 PLP.
        pool.accrue(address(reward), 2 * q);
        assertEq(pool.pending(address(reward), address(alice)), 160 ether, "alice 100 + 60");
        assertEq(pool.pending(address(reward), address(bob)), 40 ether, "bob 40");

        // A second deposit does not wipe what Bob already earned.
        pool.deposit(address(bob), 60 ether);
        assertEq(pool.pending(address(reward), address(bob)), 40 ether, "bob keeps 40 after depositing");
        pool.accrue(address(reward), 3 * q);
        assertEq(pool.pending(address(reward), address(bob)), 140 ether, "bob 40 + 100 on 100 PLP");

        // Claims pay exactly the earned amounts, once.
        assertEq(alice.claim(pool, address(reward)), 220 ether, "alice 160 + 60");
        assertEq(bob.claim(pool, address(reward)), 140 ether, "bob claim");
        assertEq(alice.claim(pool, address(reward)), 0, "nothing twice");
        assertEq(reward.balanceOf(address(alice)), 220 ether, "alice RWD");
        assertEq(reward.balanceOf(address(bob)), 140 ether, "bob RWD");
        assertEq(reward.balanceOf(address(pool)), 640 ether, "pool keeps the rest");

        // Only the PLP can call the hook, and the pool is wired once.
        vm.expectRevert(bytes("only plp"));
        pool.onPLPTransfer(address(alice), address(this));
        vm.expectRevert(bytes("pool set"));
        plp.setPool(address(this));
    }
}
