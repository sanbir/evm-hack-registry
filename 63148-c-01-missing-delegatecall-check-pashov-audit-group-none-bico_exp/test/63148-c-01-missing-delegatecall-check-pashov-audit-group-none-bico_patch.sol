// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// ComposableExecutionModule.executeComposableDelegateCall() now starts with
// require(THIS_ADDRESS != address(this)), the check Biconomy shipped in the
// fixes-review commit c42ded5 of bcnmy/composability. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/63148-c-01-missing-delegatecall-check-pashov-audit-group-none-bico.sol";

/// @dev A minimal smart account that runs the module the intended way:
/// execute(mode = delegatecall) -> module.executeComposableDelegateCall in the account's context.
contract MockDelegatecallAccount {
    function executeDelegatecall(address module, ComposableExecution[] calldata executions) external {
        (bool ok, bytes memory ret) =
            module.delegatecall(abi.encodeCall(ComposableExecutionModule.executeComposableDelegateCall, (executions)));
        if (!ok) {
            assembly {
                revert(add(ret, 0x20), mload(ret))
            }
        }
    }
}

// Patch verification for finding 63148 ([C-01] Missing DelegateCall check, Biconomy Composability).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63148-c-01-missing-delegatecall-check-pashov-audit-group-none-bico_exp.sol.
//
// Run offline: forge test --offline -vv
contract BiconomyMissingDelegatecallPatchTest is Test {
    /// Same attack, patched module: the direct CALL to executeComposableDelegateCall reverts,
    /// so the composed writeStorage never runs and the account's slot stays empty.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StorageContract s = e.storageContract();
        address module = address(e.module());
        bytes32 slot = e.SLOT_B_0();
        address account = e.MOCK_ACCOUNT();
        assertEq(s.readStorageFor(account, module, slot), bytes32(0), "setup: slot empty");

        vm.expectRevert(bytes("DelegateCallOnly"));
        e.run();

        // The harm did not happen: the account-namespace slot was never written.
        assertEq(s.readStorageFor(account, module, slot), bytes32(0), "slot still empty");
        assertEq(e.valueAfter(), bytes32(0), "no corrupted value recorded");
    }

    /// Any direct caller is rejected, not only the Exploit contract.
    function test_patched_directCallFromAnyoneReverts() public {
        StorageContract s = new StorageContract();
        ComposableExecutionModule m = new ComposableExecutionModule();
        ComposableExecution[] memory ex = _writeExec(s, keccak256("slot"), 7, address(0xACC0));

        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("DelegateCallOnly"));
        m.executeComposableDelegateCall(ex);
    }

    /// The intended path still works: an account that delegatecalls the module runs its
    /// composed executions in its own context and writes its own storage namespace.
    function test_patched_accountDelegatecallStillWorks() public {
        StorageContract s = new StorageContract();
        ComposableExecutionModule m = new ComposableExecutionModule();
        MockDelegatecallAccount account = new MockDelegatecallAccount();
        bytes32 slot = keccak256("slot");

        account.executeDelegatecall(address(m), _writeExec(s, slot, 420, address(account)));

        // Under delegatecall the account is msg.sender of writeStorage, so the value lands in
        // the account's own namespace.
        assertEq(uint256(s.readStorageFor(address(account), address(account), slot)), 420, "account write");
        assertEq(m.thisAddress(), address(m), "module identity unchanged");
    }

    function _writeExec(StorageContract s, bytes32 slot, uint256 value, address account)
        internal
        pure
        returns (ComposableExecution[] memory ex)
    {
        ex = new ComposableExecution[](1);
        ex[0] = ComposableExecution({
            to: address(s),
            value: 0,
            callData: abi.encodeWithSelector(StorageContract.writeStorage.selector, slot, value, account)
        });
    }
}
