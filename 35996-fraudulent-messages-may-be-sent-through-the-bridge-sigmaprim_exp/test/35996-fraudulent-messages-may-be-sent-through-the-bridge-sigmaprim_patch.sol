// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Bridge.processMessage treats
// SignalService as a special address and never invokes it, the check Taiko added in PR 15385
// (Sigma Prime's report cites PR 15577, which later added an owner-set ban list on top).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/35996-fraudulent-messages-may-be-sent-through-the-bridge-sigmaprim.sol";

// Patch verification for finding 35996 (Sigma Prime, Taiko: fraudulent messages through the bridge).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/35996-fraudulent-messages-may-be-sent-through-the-bridge-sigmaprim_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35996PatchTest is Test {
    uint256 constant N = 100 ether;

    /// Same attack, patched Bridge: the spoof message is consumed without calling
    /// SignalService, so the forged withdrawal finds no signal and reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Bridge bridge = e.bridge();
        Asset token = e.token();
        SignalService signal = e.signal();

        vm.expectRevert(bytes("signal"));
        e.run();

        // The revert rolled back the 100 minted to the bridge inside run(); fund the
        // bridge outside the attack and replay the two messages to show nothing moves.
        token.mint(address(bridge), N);
        Bridge.Message memory steal;
        steal.owner = address(e);
        steal.to = address(e);
        steal.value = N;
        bytes32 h = bridge.sendMessage(steal);

        Bridge.Message memory spoof;
        spoof.owner = address(this);
        spoof.to = address(signal);
        spoof.data = abi.encodeWithSelector(SignalService.sendSignal.selector, h);
        bridge.processMessage(spoof); // consumed, SignalService not called

        assertEq(bridge.invoked(), address(0), "signal service not invoked");
        assertFalse(signal.signaled(address(bridge), h), "no signal stored under the bridge");

        vm.expectRevert(bytes("signal"));
        bridge.processMessage(steal);

        console2.log("bridge balance", token.balanceOf(address(bridge)));
        console2.log("attacker balance", token.balanceOf(address(e)));
        assertEq(token.balanceOf(address(bridge)), N, "bridge keeps 100");
        assertEq(token.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(bridge.released(), 0, "nothing released");
        assertEq(e.got(), 0, "exploit credited nothing");
    }

    /// The bridge still pays a withdrawal that was genuinely signaled by the bridge
    /// (modelled as the bridge itself calling sendSignal, as Bridge.sendMessage does on
    /// the source chain), and only for that exact message.
    function test_patched_signaledWithdrawalStillPays() public {
        Asset token = new Asset();
        SignalService signal = new SignalService();
        Bridge bridge = new Bridge(signal, token);
        address user = makeAddr("user");
        token.mint(address(bridge), N);

        Bridge.Message memory m;
        m.owner = user;
        m.to = user;
        m.value = 40 ether;
        bytes32 h = bridge.sendMessage(m);

        // An unsignaled message is still rejected.
        vm.expectRevert(bytes("signal"));
        bridge.processMessage(m);

        vm.prank(address(bridge));
        signal.sendSignal(h);

        bridge.processMessage(m);
        assertEq(token.balanceOf(user), 40 ether, "user paid");
        assertEq(token.balanceOf(address(bridge)), 60 ether, "bridge keeps the rest");
        assertEq(bridge.released(), 40 ether, "released");

        // A different amount for the same owner has no signal.
        m.value = 60 ether;
        vm.expectRevert(bytes("signal"));
        bridge.processMessage(m);
    }

    /// A message aimed at SignalService is consumed without effect, for any caller and
    /// any calldata, and the strict entry point still rejects it.
    function test_patched_signalServiceTargetIsInert() public {
        Asset token = new Asset();
        SignalService signal = new SignalService();
        Bridge bridge = new Bridge(signal, token);
        bytes32 h = keccak256("any hash");

        Bridge.Message memory spoof;
        spoof.to = address(signal);
        spoof.data = abi.encodeWithSelector(SignalService.sendSignal.selector, h);

        vm.prank(makeAddr("anyone"));
        bridge.processMessage(spoof);
        assertFalse(signal.signaled(address(bridge), h), "no signal stored");
        assertEq(bridge.invoked(), address(0), "nothing invoked");

        vm.expectRevert(bytes("banned"));
        bridge.processStrict(spoof);
    }
}
