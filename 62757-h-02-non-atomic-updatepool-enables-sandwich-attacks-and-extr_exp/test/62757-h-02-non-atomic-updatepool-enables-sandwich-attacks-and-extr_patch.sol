// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): YuzuILP.updatePool() takes the
// poolSize the manager priced against and reverts when it no longer matches, the check Yuzu
// shipped for H-02 (ouroboros-contracts commit 85076ff). The Manager passes the 180 it saw
// before the front-run redeem. Everything else is the vulnerable file, including the Exploit.
import {Exploit, MockToken, YuzuILP, Manager, Victim} from
    "../patch/src/test/62757-h-02-non-atomic-updatepool-enables-sandwich-attacks-and-extr.sol";

// Patch verification for finding 62757 (non-atomic updatePool, Pashov YuzuUSD H-02).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62757-h-02-non-atomic-updatepool-enables-sandwich-attacks-and-extr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62757PatchTest is Test {
    /// Same attack, patched YuzuILP: the manager's update carries the stale 180 as the
    /// current size, the pool holds 150, so updatePool reverts and run() unwinds.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        YuzuILP ilp = e.ilp();

        vm.expectRevert(bytes("InvalidCurrentPoolSize"));
        e.run();

        assertEq(token.balanceOf(address(e)), 90 ether, "user1 keeps exactly its 90, no extra 12");
        assertEq(token.balanceOf(address(e.victim())), 90 ether, "user2's 90 untouched");
        assertEq(ilp.poolSize(), 0, "no stale poolSize written");
        assertEq(ilp.inflated(), 0, "nothing paid above shares burned");
    }

    /// The same sequence as separate transactions: the stale update reverts on its own,
    /// user1's back-run redeem is priced on the real pool, and user2 stays fully backed.
    function test_patched_staleUpdateRevertsAndRedeemsStayFair() public {
        MockToken token = new MockToken();
        Victim victim = new Victim();
        Manager manager = new Manager();
        YuzuILP ilp = new YuzuILP(token, address(manager));
        manager.setIlp(ilp);
        token.mint(address(this), 90 ether);
        token.mint(address(victim), 90 ether);
        token.approve(address(ilp), type(uint256).max);
        victim.approve(token, address(ilp));
        ilp.deposit(90 ether);
        victim.deposit(ilp, 90 ether);

        assertEq(ilp.redeem(30 ether), 30 ether, "front-run redeem pays 30");
        vm.expectRevert(bytes("InvalidCurrentPoolSize"));
        manager.push();
        assertEq(ilp.poolSize(), 150 ether, "poolSize still matches the 150 held");
        assertEq(ilp.redeem(60 ether), 60 ether, "back-run redeem pays the fair 60, not 72");

        assertEq(token.balanceOf(address(this)), 90 ether, "user1 leaves with its 90 principal");
        assertEq(token.balanceOf(address(ilp)), 90 ether, "user2's 90 shares are fully backed");
        assertEq(ilp.shares(address(victim)), 90 ether, "user2 shares unchanged");
        assertEq(ilp.inflated(), 0, "nothing paid above shares burned");
    }

    /// The manager can still update the pool: a fresh update (current size read just before)
    /// applies the new size and yield rate, and redeems use it.
    function test_patched_freshUpdateStillApplies() public {
        MockToken token = new MockToken();
        Victim victim = new Victim();
        YuzuILP ilp = new YuzuILP(token, address(this)); // this test is the pool manager
        token.mint(address(this), 90 ether);
        token.mint(address(victim), 90 ether);
        token.approve(address(ilp), type(uint256).max);
        victim.approve(token, address(ilp));
        ilp.deposit(90 ether);
        victim.deposit(ilp, 90 ether);

        // 10% yield arrives (18 tokens) and the manager books it against the size it just read.
        token.mint(address(ilp), 18 ether);
        vm.warp(1 days);
        ilp.updatePool(ilp.poolSize(), 198 ether, 100000);
        assertEq(ilp.poolSize(), 198 ether, "new size applied");
        assertEq(ilp.dailyLinearYieldRatePpm(), 100000, "new yield rate applied");
        assertEq(ilp.lastPoolUpdateTimestamp(), 1 days, "update timestamp written");

        // A redeem moves poolSize; an update prepared before it is rejected, a re-read one applies.
        assertEq(ilp.redeem(30 ether), 33 ether, "30 shares pay 33 at the updated size");
        vm.expectRevert(bytes("InvalidCurrentPoolSize"));
        ilp.updatePool(198 ether, 198 ether, 100000);
        ilp.updatePool(ilp.poolSize(), 165 ether, 50000);
        assertEq(ilp.poolSize(), 165 ether, "re-read update applied");
        assertEq(ilp.dailyLinearYieldRatePpm(), 50000, "re-read yield rate applied");

        // Yield-rate bound and role check are unchanged.
        vm.expectRevert(bytes("yield"));
        ilp.updatePool(165 ether, 165 ether, 1e6 + 1);
        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("role"));
        ilp.updatePool(165 ether, 165 ether, 0);
    }
}
