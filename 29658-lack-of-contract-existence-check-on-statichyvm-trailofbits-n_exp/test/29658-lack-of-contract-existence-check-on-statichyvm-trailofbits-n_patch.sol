// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StaticHyVM.doDelegateCall()
// reverts with AddressNotContract(hyvm) when hyvm has no code, the check HyVM shipped in
// commit 7791799 (PR #47). Everything else is byte-for-byte the vulnerable file, including
// the Exploit, the Vault and the control runner StaticHyVMChecked.
import "../patch/src/test/29658-lack-of-contract-existence-check-on-statichyvm-trailofbits-n.sol";

/// A HyVM stand-in with code that executes the payload and returns normally.
contract GuardPasses {
    fallback() external {
        assembly {
            mstore(0, 0x2a)
            return(0, 32)
        }
    }
}

/// A HyVM stand-in with code whose guard payload rejects the call.
contract GuardRejects {
    fallback() external {
        revert("guard rejected");
    }
}

// Patch verification for finding 29658 (no contract-existence check in StaticHyVM).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/29658-lack-of-contract-existence-check-on-statichyvm-trailofbits-n_exp.sol.
//
// Run offline: forge test --offline -vv
contract StaticHyVMPatchTest is Test {
    address constant EMPTY = address(0x000000000000000000000000000000000000bEEF);
    address constant USER = address(0xA11CE);

    /// Same attack, patched StaticHyVM: the delegatecall to the empty hyvm is refused, so the
    /// open vault's withdraw reverts and no tokens move.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.hyvm().hyvm().code.length, 0, "setup: hyvm has no code");

        vm.expectRevert(abi.encodeWithSelector(StaticHyVM.AddressNotContract.selector, EMPTY));
        e.run();
        assertEq(e.stolen(), 0, "nothing stolen");
        assertEq(e.asset().balanceOf(address(e)), 0, "caller holds nothing");

        // The same withdraw against a funded vault (the Exploit's run() rolls back its own
        // mints when it reverts, so fund one here): the 1,000 stay in the vault.
        Asset asset = new Asset();
        StaticHyVM runner = new StaticHyVM(EMPTY);
        Vault vault = new Vault(asset);
        asset.mint(address(vault), 1_000 ether);

        vm.expectRevert(abi.encodeWithSelector(StaticHyVM.AddressNotContract.selector, EMPTY));
        vault.withdraw(address(runner), USER);
        assertEq(asset.balanceOf(address(vault)), 1_000 ether, "vault keeps 1000");
        assertEq(asset.balanceOf(USER), 0, "caller got nothing");
        console2.log("vault wei after blocked withdraw", asset.balanceOf(address(vault)));
    }

    /// With a real hyvm (an address with code) StaticHyVM still runs the payload and returns its
    /// data, and a vault that trusts it releases funds to an honest user.
    function test_patched_hyvmWithCodeStillRuns() public {
        GuardPasses guard = new GuardPasses();
        StaticHyVM runner = new StaticHyVM(address(guard));
        bytes memory out = runner.run(hex"01");
        assertEq(abi.decode(out, (uint256)), 0x2a, "payload executed, data returned");

        Asset asset = new Asset();
        Vault vault = new Vault(asset);
        asset.mint(address(vault), 1_000 ether);
        vault.withdraw(address(runner), USER);
        assertEq(asset.balanceOf(USER), 1_000 ether, "honest withdraw released 1000");
        assertEq(asset.balanceOf(address(vault)), 0, "vault emptied by the legitimate withdraw");
    }

    /// A hyvm whose payload fails still reverts with DelegateFailed, and the self-only guard on
    /// doDelegateCall is unchanged.
    function test_patched_failingPayloadAndOnlySelfUnchanged() public {
        GuardRejects guard = new GuardRejects();
        StaticHyVM runner = new StaticHyVM(address(guard));

        Asset asset = new Asset();
        Vault vault = new Vault(asset);
        asset.mint(address(vault), 1_000 ether);
        vm.expectRevert(StaticHyVM.DelegateFailed.selector);
        vault.withdraw(address(runner), USER);
        assertEq(asset.balanceOf(address(vault)), 1_000 ether, "rejected payload keeps funds");

        vm.expectRevert(StaticHyVM.OnlySelf.selector);
        runner.doDelegateCall(hex"01");
    }
}
