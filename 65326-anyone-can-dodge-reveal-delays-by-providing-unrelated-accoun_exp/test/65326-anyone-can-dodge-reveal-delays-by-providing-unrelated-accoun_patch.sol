// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RLN.slashReveal() inlines the
// reward payout and reverts RLN__InvalidCommitment unless the committed `account` is the
// member that owns the revealed private key, the fix Status shipped in commit 62021fc.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import {
    Exploit,
    RLN,
    MiniToken,
    MiniPoseidon,
    MiniKarma
} from "../patch/src/test/65326-anyone-can-dodge-reveal-delays-by-providing-unrelated-accoun.sol";

// Patch verification for finding 65326 (reveal delay dodged with an unrelated account).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65326-anyone-can-dodge-reveal-delays-by-providing-unrelated-accoun_exp.sol.
//
// Run offline: forge test --offline -vv
contract RLNRevealDelayDodgePatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant BOB = address(uint160(0xB0B0));
    address internal constant HONEST = address(uint160(0xA5A5));
    address internal constant SECOND = address(uint160(0xC3C3));
    bytes32 internal constant PK = keccak256("rln-victim-private-key");
    uint256 internal constant WINDOW = 1 hours;

    /// Same attack, patched RLN: the same-block reveal against the unrelated account reverts,
    /// so the attacker is paid nothing and Bob stays registered for the queued slashers.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken reward = MiniToken(e.rewardTokenAddr());
        RLN rln = RLN(e.rlnAddr());
        uint256 idc = e.poseidon().hash(uint256(PK));

        vm.expectRevert(RLN.RLN__InvalidCommitment.selector);
        e.run();

        assertEq(reward.balanceOf(ATTACKER), 0, "attacker got no slash reward");
        assertEq(reward.totalSupply(), 0, "no reward minted at all");
        (address member,) = rln.members(idc);
        assertEq(member, BOB, "Bob is still registered (not slashed)");
    }

    /// The first slasher to commit against the true account can still reveal at once and is paid.
    function test_patched_honestSlashOnTrueAccountPays() public {
        (RLN rln, MiniToken reward, uint256 idc) = _deploy();

        rln.slashCommit(BOB, keccak256(abi.encodePacked(PK, HONEST)));
        rln.slashReveal(BOB, PK, HONEST);

        assertEq(reward.balanceOf(HONEST), 1 ether, "honest slasher paid the reward");
        (address member,) = rln.members(idc);
        assertEq(member, address(0), "Bob was slashed");
    }

    /// The queue still works: a second commit on the true account must wait the window,
    /// then reveals successfully once it opens.
    function test_patched_queuedSlasherRevealsAfterDelay() public {
        (RLN rln, MiniToken reward,) = _deploy();

        rln.slashCommit(BOB, keccak256(abi.encodePacked(PK, HONEST)));
        rln.slashCommit(BOB, keccak256(abi.encodePacked(PK, SECOND)));

        vm.expectRevert(RLN.RLN__RevealWindowNotStarted.selector);
        rln.slashReveal(BOB, PK, SECOND);

        vm.warp(block.timestamp + WINDOW);
        rln.slashReveal(BOB, PK, SECOND);
        assertEq(reward.balanceOf(SECOND), 1 ether, "queued slasher paid after the delay");
    }

    function _deploy() internal returns (RLN rln, MiniToken reward, uint256 idc) {
        reward = new MiniToken("Slash Reward", "SLASH-REWARD");
        MiniPoseidon poseidon = new MiniPoseidon();
        MiniKarma karma = new MiniKarma(address(reward), 1 ether);
        rln = new RLN(address(poseidon), address(karma), WINDOW);
        idc = poseidon.hash(uint256(PK));
        rln.register(idc, BOB);
        rln.grantSlasher(address(this));
    }
}
