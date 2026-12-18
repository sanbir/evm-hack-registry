// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LSP6KeyManager._execute
// calls _nonReentrantAfter() only for the outermost call, the fix LUKSO shipped for
// TRST-H-1 (lsp-smart-contracts PR #576, commit 585ba71). Everything else is the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/18974-trst-h-1-reentrancy-protection-can-likely-be-bypassed-trust.sol";

/// An honest controller with CALL only. It pulls any amount through the KeyManager and
/// does nothing when the integration calls it back.
contract HonestController is IReentrant {
    LSP6KeyManager public km;
    address public module;
    bool public didReenter;

    constructor(address _km) {
        km = LSP6KeyManager(_km);
    }

    function bind(address _module) external {
        module = _module;
    }

    function pull(uint256 amount) external {
        bytes memory inner = abi.encodeWithSelector(AllowanceModule.pull.selector, address(this), amount);
        km.execute(abi.encodeWithSelector(Profile.execute.selector, uint256(0), module, uint256(0), inner));
    }

    function reenter() external override {}
}

// Patch verification for finding 18974 (TRST-H-1, LSP6 reentrancy guard cleared by a
// permitted reentry). The control (the attack succeeds on the original code) is the PoC's
// own test, test/18974-trst-h-1-reentrancy-protection-can-likely-be-bypassed-trust_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding18974PatchTest is Test {
    /// Same attack, patched KeyManager: the integration's permitted reentry no longer clears
    /// the guard, so the controller's second execute needs REENTRANCY and reverts. Only one
    /// 400 TOK pull is paid and run()'s own "double pull failed" check reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        Profile profile = e.profile();
        AllowanceModule module = e.module();

        vm.expectRevert(bytes("double pull failed"));
        e.run();

        assertEq(token.balanceOf(address(profile)), 1000e18, "profile keeps all 1000 TOK");
        assertEq(token.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(module.spent(address(e)), 0, "cap unused");

        // The attack's own step, without run()'s final checks: one pull and one reentry try.
        e.poke();
        assertEq(token.balanceOf(address(e)), 400e18, "only the capped pull was paid");
        assertEq(token.balanceOf(address(profile)), 600e18, "the extra 400 TOK stayed");
        assertEq(module.spent(address(e)), 400e18, "spent equals the cap");
        assertEq(e.integration().reentryAttempts(), 1, "the integration did call reenter");
        assertEq(e.integration().reentryBlocked(), 1, "the guard reverted the second execute");
        assertFalse(e.didReenter(), "the reverted reentry did not stick");

        vm.expectRevert(bytes("over cap"));
        e.poke();
        assertEq(token.balanceOf(address(e)), 400e18, "a later pull still cannot pass the cap");
    }

    /// The KeyManager still works: the integration's permitted reentry (setReceipt) runs inside
    /// a pull, the guard is cleared once the outermost execute ends, and an honest controller
    /// can pull again in a later call up to the cap.
    function test_patched_permittedReentryAndRepeatPullsStillWork() public {
        Token token = new Token();
        Profile profile = new Profile(address(token));
        LSP6KeyManager km = new LSP6KeyManager(address(profile));
        profile.setKeyManager(address(km));
        HonestController alice = new HonestController(address(km));
        Integration integration = new Integration(address(km), address(alice), address(profile));
        AllowanceModule module = new AllowanceModule(address(profile), address(integration));
        integration.bind(address(module));
        alice.bind(address(module));
        km.bind(address(integration), address(module));
        profile.setModule(address(module));
        profile.setPermissions(address(alice), km._PERMISSION_CALL());
        profile.setPermissions(address(integration), km._PERMISSION_REENTRANCY());
        token.mint(address(profile), 1000e18);

        alice.pull(150e18);
        assertEq(profile.lastReceiptTo(), bytes32(uint256(uint160(address(alice)))), "receipt written by reentry");
        assertEq(profile.lastReceiptAmount(), 150e18, "receipt amount");
        assertEq(integration.reentryBlocked(), 0, "no-op callback did not revert");

        // A second execute in a new call: the guard was cleared by the outermost call, so the
        // controller does not need REENTRANCY.
        alice.pull(250e18);
        assertEq(token.balanceOf(address(alice)), 400e18, "both pulls paid");
        assertEq(token.balanceOf(address(profile)), 600e18, "profile balance");
        assertEq(module.spent(address(alice)), 400e18, "spent at the cap");
        assertEq(profile.lastReceiptAmount(), 250e18, "second receipt written");

        vm.expectRevert(bytes("over cap"));
        alice.pull(1);
    }
}
