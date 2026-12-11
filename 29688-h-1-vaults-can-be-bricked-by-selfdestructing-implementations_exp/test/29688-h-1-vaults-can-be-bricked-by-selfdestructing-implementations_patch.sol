// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VestingEscrowVuln inherits
// OnlyDelegateCall and vote() carries its onlyDelegateCall modifier, the fix Rio shipped in
// rio-org/rio-vesting-escrow#6. Everything else is byte-for-byte the vulnerable file,
// including Bomb and the Exploit that runs the attack.
import "../patch/src/test/29688-h-1-vaults-can-be-bricked-by-selfdestructing-implementations.sol";

// Patch verification for finding 29688 (H-1, vaults bricked by selfdestruct()ing the
// implementation through forged immutable args). The control (the attack succeeds on the
// original code) is the PoC's own test,
// test/29688-h-1-vaults-can-be-bricked-by-selfdestructing-implementations_exp.sol.
//
// Run offline: forge test --offline -vv
contract SelfdestructBrickPatchTest is Test {
    /// Same attack, patched implementation: the forged direct vote() call reverts in
    /// onlyDelegateCall, Bomb's code is never delegatecalled, and the implementation keeps
    /// its code and its ETH.
    function test_patched_exploitBlocked() public {
        // 1. The PoC's own Exploit.run(): Bomb.attack() now returns false, so the run's
        //    require(attackCallSucceeded, ...) reverts and nothing is destroyed.
        Exploit exploit = new Exploit();
        vm.deal(address(this), 1 ether);
        vm.expectRevert(bytes("attack call should succeed (selfdestruct does not revert)"));
        exploit.run{value: 1 ether}();
        assertEq(address(this).balance, 1 ether, "the 1 ETH came back with the revert");

        // 2. The same steps outside the reverting wrapper, so the victim's state can be
        //    asserted after the attack.
        VestingEscrowVuln impl = new VestingEscrowVuln();
        Bomb bomb = new Bomb();
        new Funder{value: 1 ether}(payable(address(impl)));
        assertEq(address(impl).balance, 1 ether, "setup: implementation holds 1 ETH");

        bool success = bomb.attack(address(impl));
        assertFalse(success, "the forged direct call must fail");
        assertEq(address(impl).balance, 1 ether, "implementation keeps its ETH: no selfdestruct ran");
        assertGt(_codeSize(address(impl)), 0, "implementation keeps its code");

        // 3. The failure is the new guard, not the recipient check: the forged tail still
        //    names Bomb as recipient(), and the call reverts with CALL_NOT_DELEGATE_CALL().
        bytes memory forged = abi.encodePacked(
            bytes4(keccak256("vote()")), abi.encodePacked(address(bomb), uint160(0), address(bomb))
        );
        vm.prank(address(bomb));
        (bool ok, bytes memory ret) = address(impl).call(forged);
        assertFalse(ok, "direct call reverts");
        assertEq(ret, abi.encodeWithSelector(OnlyDelegateCall.CALL_NOT_DELEGATE_CALL.selector), "reverts in onlyDelegateCall");

        // 4. A clone that delegates to this implementation still works after the attack.
        NoOpVotingAdaptor adaptor = new NoOpVotingAdaptor();
        VestingEscrowClone clone =
            new VestingEscrowClone(address(impl), address(new LegitFactory(address(adaptor))), address(this));
        clone.vote();
        assertEq(uint256(vm.load(address(clone), bytes32(0))), 1, "clone vote recorded after the blocked attack");
    }

    /// The honest path still works: a clone forwarding its real immutable args reaches the
    /// implementation by DELEGATECALL (address(this) is the clone, not the implementation),
    /// so onlyDelegateCall passes and the adaptor's vote() runs in the clone's storage.
    /// onlyRecipient still rejects other callers.
    function test_patched_cloneVotesThroughDelegateCall() public {
        VestingEscrowVuln impl = new VestingEscrowVuln();
        NoOpVotingAdaptor adaptor = new NoOpVotingAdaptor();
        LegitFactory legitFactory = new LegitFactory(address(adaptor));
        VestingEscrowClone clone = new VestingEscrowClone(address(impl), address(legitFactory), address(this));

        clone.vote();
        clone.vote();
        // NoOpVotingAdaptor.voteCount is slot 0; the delegatecall chain writes it in the clone.
        assertEq(uint256(vm.load(address(clone), bytes32(0))), 2, "two votes recorded in the clone's storage");
        assertEq(adaptor.voteCount(), 0, "adaptor's own storage untouched");
        assertGt(_codeSize(address(impl)), 0, "implementation untouched");

        // A caller that is not the clone's recipient is still rejected by onlyRecipient.
        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("vote failed"));
        clone.vote();
    }

    function _codeSize(address _addr) internal view returns (uint256 size) {
        assembly {
            size := extcodesize(_addr)
        }
    }

    receive() external payable {}
}
