// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Gateway.computationUnitsAvailable()
// returns the stake's own computationUnits when the lock is one epoch or shorter, the fix
// Subsquid shipped in GatewayRegistry (fix-review commit 4bcd8ee). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/58246-h-02-computationunitsavailable-can-overestimate-number-of-av.sol";

// Patch verification for finding 58246 (Pashov H-02, computationUnitsAvailable overestimates
// units when the stake is shorter than an epoch).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58246-h-02-computationunitsavailable-can-overestimate-number-of-av_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58246PatchTest is Test {
    /// Same attack, patched Gateway: the 1-block stake of 10 units reads as 10 available,
    /// so the 40-unit job fails the cap check and no reward is minted.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Reward reward = exploit.reward();
        Gateway gate = exploit.gate();

        vm.expectRevert(bytes("no units"));
        exploit.run();

        assertEq(reward.balanceOf(address(exploit)), 0, "no reward minted to the exploit");
        assertEq(gate.accepted(), 0, "no job accepted");
        assertEq(exploit.rewardPaid(), 0, "nothing paid");

        // The same 1-block stake, read outside the reverted run, is capped at what it bought.
        gate.stake(10, 1);
        assertEq(gate.computationUnitsAvailable(), 10, "1-block stake of 10 reads as 10, not 50");
    }

    /// Honest gateways still work: a short stake can use exactly the units it bought,
    /// and a multi-epoch stake keeps its per-epoch share (units * epoch / duration).
    function test_patched_stakeUnitsStillUsable() public {
        Reward reward = new Reward();
        Gateway gate = new Gateway(reward, false);

        // Lock shorter than an epoch: the whole 10 units are available and a 10-unit job is paid.
        gate.stake(10, 1);
        assertEq(gate.computationUnitsAvailable(), 10, "short lock: all 10 units");
        assertEq(gate.acceptJob(10), 10e18, "10-unit job paid");
        assertEq(reward.balanceOf(address(this)), 10e18, "reward for 10 units");

        // Lock of exactly one epoch: still the full stake.
        gate.stake(10, 5);
        assertEq(gate.computationUnitsAvailable(), 10, "one-epoch lock: 10 units");

        // Lock of two epochs: 10 units spread over 2 epochs = 5 per epoch, as before the fix.
        gate.stake(10, 10);
        assertEq(gate.computationUnitsAvailable(), 5, "two-epoch lock: 5 per epoch");
        vm.expectRevert(bytes("no units"));
        gate.acceptJob(6);
        assertEq(gate.acceptJob(5), 5e18, "5-unit job paid");
    }
}
