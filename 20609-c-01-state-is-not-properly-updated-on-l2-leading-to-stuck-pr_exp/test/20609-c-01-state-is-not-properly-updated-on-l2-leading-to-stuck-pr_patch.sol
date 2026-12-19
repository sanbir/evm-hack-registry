// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): L1Den.addToParty
// messages the same sleeper ids onto L2Den, the cross-chain update Pashov C-01
// asked for. Exploit.run is unchanged. The constructor binds L2 after the same
// four creates, because this model has no portal address.
import "../patch/src/test/20609-c-01-state-is-not-properly-updated-on-l2-leading-to-stuck-pr.sol";

// Patch verification for finding 20609 (addToParty never extends L2 sleepoors).
// The control (3 prizes stay stuck on the original code) is the PoC's own test,
// test/20609-c-01-state-is-not-properly-updated-on-l2-leading-to-stuck-pr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding20609PatchTest is Test {
    /// Same run, patched dens: addToParty grows the L2 array to 10, so the run's
    /// check that L2 stayed at length 7 reverts and no prize is left stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Prize prize = e.prize();
        SleeperNFT nft = e.nft();
        L2Den l2 = e.l2();

        vm.expectRevert(bytes("l2 stale"));
        e.run();

        assertEq(prize.balanceOf(address(l2)), 0, "den holds no stuck PRIZE");
        assertEq(prize.balanceOf(address(e)), 0, "claimer was paid nothing");
        assertEq(l2.sleeperCount(1), 0, "the reverted run left no party");
        assertEq(nft.ownerOf(8), address(0), "id 8 was not left in the den");
        assertEq(nft.ownerOf(9), address(0), "id 9 was not left in the den");
        assertEq(nft.ownerOf(10), address(0), "id 10 was not left in the den");
        console2.log("patched run reverted; den PRIZE");
        console2.log(prize.balanceOf(address(l2)));
    }

    /// An honest add messages L2. All 10 sleepers wake and the den pays 1,000 PRIZE.
    function test_patched_addedSleepersWake() public {
        Prize prize = new Prize();
        SleeperNFT nft = new SleeperNFT();
        L1Den l1 = new L1Den();
        L2Den l2 = new L2Den(prize, nft);
        l1.bindL2(l2, 1);

        uint256 i;
        for (i = 1; i <= 7; i++) {
            nft.mint(address(l2), i);
            l2.seed(1, i, 100 ether);
        }
        uint256[] memory extra = new uint256[](3);
        for (i = 0; i < 3; i++) {
            uint256 id = 8 + i;
            nft.mint(address(l2), id);
            l2.hold(id, 100 ether);
            extra[i] = id;
        }
        prize.mint(address(l2), 1000 ether);
        l1.addToParty(extra);

        assertEq(l1.length(), 3, "L1 recorded the 3 adds");
        assertEq(l2.sleeperCount(1), 10, "L2 received the same 3 ids");

        for (i = 0; i < 10; i++) {
            l2.wakeSleeper(1);
        }
        assertEq(l2.numUsed(1), 10, "every sleeper wakes");
        assertEq(prize.balanceOf(address(l2)), 0, "den paid out");
        assertEq(prize.balanceOf(address(this)), 1000 ether, "claimer receives 1000 PRIZE");
        assertEq(nft.ownerOf(8), address(this), "id 8 left the den");
        assertEq(nft.ownerOf(9), address(this), "id 9 left the den");
        assertEq(nft.ownerOf(10), address(this), "id 10 left the den");
        console2.log("patched wakes");
        console2.log(l2.numUsed(1));
        console2.log("claimer PRIZE");
        console2.log(prize.balanceOf(address(this)));
    }
}
