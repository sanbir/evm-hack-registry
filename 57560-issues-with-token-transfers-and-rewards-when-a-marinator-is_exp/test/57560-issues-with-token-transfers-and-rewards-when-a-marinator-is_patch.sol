// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MarinateV2.removeFromContractWhitelist
// collects and pays the marinator's rewards before delisting it, and _beforeTokenTransfer requires
// both parties of an mUMAMI transfer to be whitelisted, then collects both unconditionally. This is
// the fix Umami shipped in marinateV2 (Zokyo re-audit "fix#1"). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57560-issues-with-token-transfers-and-rewards-when-a-marinator-is.sol";

// Patch verification for finding 57560 (a delisted marinator's rewards are never collected).
// The control (100 RWD stuck on the original code) is the PoC's own test,
// test/57560-issues-with-token-transfers-and-rewards-when-a-marinator-is_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57560PatchTest is Test {
    MiniToken internal umami;
    MiniToken internal reward;
    MarinateV2 internal marinate;
    Marinator internal a;
    Marinator internal b;

    function _deployAndStake() internal {
        umami = new MiniToken("UMAMI", "UMAMI");
        reward = new MiniToken("Reward", "RWD");
        marinate = new MarinateV2(umami, reward);
        a = new Marinator();
        b = new Marinator();
        marinate.addToContractWhitelist(address(a));
        marinate.addToContractWhitelist(address(b));
        umami.mint(address(a), 100 ether);
        umami.mint(address(b), 100 ether);
        a.approveAll(umami, address(marinate));
        b.approveAll(umami, address(marinate));
        a.stake(marinate, 100 ether);
        b.stake(marinate, 100 ether);
        reward.mint(address(this), 1000 ether);
        reward.approve(address(marinate), type(uint256).max);
    }

    /// Same run, patched MarinateV2: delisting A pays A its 100 RWD, and A's mUMAMI transfer to B
    /// then reverts with "Not whitelisted", so the whole run is rolled back. Replaying the same
    /// steps by hand shows that no reward is stranded and the multiplied stake matches supply.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken rwd = e.reward();
        MarinateV2 m = e.marinate();

        vm.expectRevert(bytes("Not whitelisted"));
        e.run();

        // The run was rolled back: no reward is held (and stranded) by MarinateV2.
        assertEq(rwd.balanceOf(address(m)), 0, "nothing stuck");
        assertEq(m.totalMultipliedStaked(), 0, "no stake booked");

        // The same steps, on a fresh patched deployment.
        _deployAndStake();
        marinate.addReward(200 ether);
        marinate.removeFromContractWhitelist(address(a));
        assertEq(reward.balanceOf(address(a)), 100 ether, "A paid its 100 RWD on removal");
        assertEq(marinate.toBePaid(address(a)), 0, "nothing left owed to A");

        vm.expectRevert(bytes("Not whitelisted"));
        a.xfer(marinate, address(b), 100 ether);
        assertEq(marinate.totalMultipliedStaked(), marinate.totalSupply(), "multiplied stake = supply");
        assertEq(marinate.totalSupply(), 200 ether, "supply");

        b.withdraw(marinate);
        assertEq(reward.balanceOf(address(b)), 100 ether, "B paid its own 100 RWD");
        assertEq(reward.balanceOf(address(marinate)), 0, "no RWD stranded in MarinateV2");
        console2.log("A paid on removal (RWD wei)", reward.balanceOf(address(a)));
        console2.log("RWD left in MarinateV2", reward.balanceOf(address(marinate)));
    }

    /// Transfers between whitelisted marinators still work and settle both sides' rewards first;
    /// claims and withdrawals pay the right amounts; a delisted marinator is paid on removal and
    /// withdraws its UMAMI once relisted; the multiplied stake keeps tracking supply.
    function test_patched_whitelistedTransfersAndRewardsStillWork() public {
        _deployAndStake();
        marinate.addReward(200 ether); // 100 RWD owed to each

        a.xfer(marinate, address(b), 50 ether);
        assertEq(marinate.balanceOf(address(a)), 50 ether, "A balance");
        assertEq(marinate.balanceOf(address(b)), 150 ether, "B balance");
        assertEq(marinate.toBePaid(address(a)), 100 ether, "A collected before the transfer");
        assertEq(marinate.toBePaid(address(b)), 100 ether, "B collected before the transfer");
        assertEq(marinate.totalMultipliedStaked(), 200 ether, "multiplied stake = supply");

        a.claim(marinate);
        assertEq(reward.balanceOf(address(a)), 100 ether, "A claimed 100");

        marinate.addReward(200 ether); // 50 to A (50 mUMAMI), 150 to B (150 mUMAMI)
        b.withdraw(marinate);
        assertEq(reward.balanceOf(address(b)), 250 ether, "B: 100 + 150");
        assertEq(umami.balanceOf(address(b)), 150 ether, "B gets its 150 UMAMI back");

        marinate.removeFromContractWhitelist(address(a));
        assertEq(reward.balanceOf(address(a)), 150 ether, "A paid its 50 on removal");
        // As in Umami's shipped hook, a delisted marinator cannot move or burn mUMAMI...
        vm.expectRevert(bytes("Not whitelisted"));
        a.withdraw(marinate);
        // ...until it is whitelisted again; then it withdraws its stake normally.
        marinate.addToContractWhitelist(address(a));
        a.withdraw(marinate);
        assertEq(umami.balanceOf(address(a)), 50 ether, "relisted A withdraws its UMAMI");
        assertEq(reward.balanceOf(address(a)), 150 ether, "no double payment after relist");
        assertEq(marinate.totalSupply(), 0, "all burned");
        assertEq(marinate.totalMultipliedStaked(), 0, "multiplied stake back to 0");
        assertEq(reward.balanceOf(address(marinate)), 0, "every RWD paid out");
    }
}
