// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ZeroLocker.merge() now
// arms the same-block flash-vote guard for the destination lock
// (`ownershipChange[_to] = block.number;`), as the finding recommends (with
// block.number, the value the guard compares against). Everything else is the
// vulnerable file unchanged, including the Exploit and the attack it runs.
import "../patch/src/test/40818-a-malicious-user-can-inflate-his-voting-power-via-merge-cant.sol";

// Patch verification for finding 40818 (ZeroLocker.merge() voting-power inflation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/40818-a-malicious-user-can-inflate-his-voting-power-via-merge-cant_exp.sol.
//
// Run (local, no fork): forge test --offline -vv
contract MergeVotingInflationPatchTest is Test {
    /// Same attack, patched locker: after each merge the destination lock reads 0 weight
    /// in the same block, so the vote -> merge -> vote chain counts the whale stake once.
    /// The exploit's own harm check `require(inflated > honest * 3, "no inflation")`
    /// then reverts, and no excess voting power is minted.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        ZeroLocker locker = exploit.locker();
        VoteMarker marker = exploit.marker();

        vm.expectRevert(bytes("no inflation"));
        exploit.run();

        assertEq(marker.balanceOf(address(this)), 0, "no manufactured voting power");
        assertEq(marker.totalSupply(), 0, "nothing minted");
        assertEq(exploit.inflatedVotingPower(), 0, "attack rolled back");
        assertEq(locker.tokenId(), 0, "whole run reverted");
    }

    /// The tally the attack would produce on the patched locker, without the exploit's
    /// final require: the whale stake is counted once (on lock #1), every merged-into
    /// lock votes 0 in that block, so the total cannot exceed the honest weight.
    function test_patched_voteMergeChainCountsStakeOnce() public {
        MockZERO zero = new MockZERO(100_000 ether);
        ZeroLocker locker = new ZeroLocker(address(zero));
        zero.approve(address(locker), type(uint256).max);

        uint256[11] memory ids;
        ids[0] = locker.createLock(100 ether, 20 weeks);
        for (uint256 i = 1; i < 10; i++) {
            ids[i] = locker.createLock(100, 20 weeks);
        }
        skip(3 weeks);
        vm.roll(block.number + 1);

        uint256 honest;
        for (uint256 i; i < 9; i++) {
            honest += locker.balanceOfNFT(ids[i]);
        }

        uint256 tally;
        for (uint256 i; i < 9; i++) {
            uint256 w = locker.balanceOfNFT(ids[i]);
            if (i > 0) assertEq(w, 0, "merged-into lock votes 0 in the merge block");
            tally += w;
            locker.merge(ids[i], ids[i + 1]);
        }
        emit log_named_uint("honest voting power ", honest);
        emit log_named_uint("patched attack tally", tally);
        assertLe(tally, honest, "no inflation");
        assertGt(tally, 0, "the whale lock still voted once");
    }

    /// merge() still works for an honest user: the stake is combined into _to, _from is
    /// burned and emptied, and from the next block _to votes with the combined weight.
    function test_patched_mergeCombinesLocksAndVotesNextBlock() public {
        MockZERO zero = new MockZERO(1_000 ether);
        ZeroLocker locker = new ZeroLocker(address(zero));
        zero.approve(address(locker), type(uint256).max);

        uint256 a = locker.createLock(60 ether, 20 weeks);
        uint256 b = locker.createLock(40 ether, 10 weeks);
        vm.roll(block.number + 1);
        uint256 before = locker.balanceOfNFT(a) + locker.balanceOfNFT(b);

        locker.merge(a, b);

        (int128 amountA, uint256 endA) = locker.locked(a);
        (int128 amountB, uint256 endB) = locker.locked(b);
        assertEq(amountA, 0, "from emptied");
        assertEq(endA, 0, "from end cleared");
        assertEq(locker.idToOwner(a), address(0), "from burned");
        assertEq(amountB, 100 ether, "stake combined into _to");
        assertGt(endB, block.timestamp + 19 weeks, "longer end kept");
        assertEq(locker.ownershipChange(b), block.number, "guard armed for _to");
        assertEq(locker.balanceOfNFT(b), 0, "no vote in the merge block");

        vm.roll(block.number + 1);
        uint256 afterMerge = locker.balanceOfNFT(b);
        emit log_named_uint("weight of both locks before merge", before);
        emit log_named_uint("weight of merged lock next block ", afterMerge);
        assertGt(afterMerge, before, "combined lock votes with the summed stake on the longer end");
        assertEq(zero.balanceOf(address(locker)), 100 ether, "tokens stay in the locker");
    }
}
