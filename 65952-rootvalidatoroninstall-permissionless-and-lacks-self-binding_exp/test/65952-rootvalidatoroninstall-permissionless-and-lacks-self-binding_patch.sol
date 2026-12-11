// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RootValidator.onInstall
// rejects a short payload, requires the bound address to be msg.sender and refuses a
// second write, the fix Molecule shipped in onchainlabs commit 33db38b. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/65952-rootvalidatoroninstall-permissionless-and-lacks-self-binding.sol";

// Patch verification for finding 65952 (RootValidator.onInstall rebinding).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65952-rootvalidatoroninstall-permissionless-and-lacks-self-binding_exp.sol.
//
// Run offline: forge test --offline -vv
contract RootValidatorPatchTest is Test {
    address constant OWNER = address(0xA11CE);

    /// Same attack, patched RootValidator: the executor-routed onInstall(FakeSigner)
    /// reverts inside the validator, executeFromExecutor turns that into "inner", and the
    /// account keeps its binding and its 5 ETH.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        OnChainLab account = e.account();
        Token token = e.token();
        RootValidator validator = e.validator();
        assertEq(validator.bound(address(account)), address(account), "setup: self-bound");
        assertEq(token.balanceOf(address(account)), 5 ether, "setup: 5 ETH");

        vm.expectRevert(bytes("inner"));
        e.run();

        assertEq(validator.bound(address(account)), address(account), "binding unchanged");
        assertEq(token.balanceOf(address(account)), 5 ether, "account keeps 5 ETH");
        assertEq(token.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(e.stolen(), 0, "nothing stolen");
    }

    /// The direct rebind paths are closed too: a third party cannot bind the account,
    /// and the account itself cannot overwrite its binding, even with its own address.
    function test_patched_rebindRejectedWithProtocolErrors() public {
        Exploit e = new Exploit();
        OnChainLab account = e.account();
        RootValidator validator = e.validator();
        address fake = address(e.fake());

        // Payload names an address other than the caller.
        vm.prank(address(account));
        vm.expectRevert(
            abi.encodeWithSelector(RootValidator.InstallSenderMismatch.selector, address(account), fake)
        );
        validator.onInstall(abi.encodePacked(fake));

        // Self-binding again is refused: the binding is set once.
        vm.prank(address(account));
        vm.expectRevert(abi.encodeWithSelector(RootValidator.AlreadyInitialized.selector, address(account)));
        validator.onInstall(abi.encodePacked(address(account)));

        // Short payload gets a clear error instead of a slice panic.
        vm.expectRevert(abi.encodeWithSelector(RootValidator.InvalidInstallData.selector, uint256(4)));
        validator.onInstall(hex"deadbeef");

        assertEq(validator.bound(address(account)), address(account), "binding unchanged");
    }

    /// Honest flow still works: a new account binds itself at deployment and its owner
    /// can move funds through execute(); a stranger still cannot.
    function test_patched_installAndOwnerExecuteStillWork() public {
        Token token = new Token();
        RootValidator validator = new RootValidator();
        OnChainLab account = new OnChainLab(IValidator(address(validator)), token, OWNER);
        assertEq(validator.bound(address(account)), address(account), "account bound itself");
        token.mint(address(account), 5 ether);

        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("sig"));
        account.execute(address(0xBEEF), 1 ether);

        vm.prank(OWNER);
        account.execute(address(0xB0B), 2 ether);
        assertEq(token.balanceOf(address(0xB0B)), 2 ether, "owner payment delivered");
        assertEq(token.balanceOf(address(account)), 3 ether, "account debited");
    }
}
