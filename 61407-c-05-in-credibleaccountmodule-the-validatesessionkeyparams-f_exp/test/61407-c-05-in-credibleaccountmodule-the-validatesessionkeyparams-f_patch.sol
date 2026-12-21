// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): validateSessionKeyParams
// is renamed to _validateSessionKeyParams and made internal, the fix Etherspot
// shipped for Shieldify C-05. The Exploit sends the same calldata as before (it
// reaches the old selector through ICredibleAccountModuleV1, because the patched
// contract no longer has it).
import "../patch/src/test/61407-c-05-in-credibleaccountmodule-the-validatesessionkeyparams-f.sol";

/// A module built on the patched base: validateUserOp-style callers still reach
/// the now-internal _validateSessionKeyParams.
contract SessionValidatorHarness is CredibleAccountModule {
    constructor(Token token_) CredibleAccountModule(token_) {}

    function validateFromUserOp(address sessionKey, PackedUserOperation calldata userOp) external returns (bool) {
        return _validateSessionKeyParams(sessionKey, userOp);
    }
}

// Patch verification for finding 61407 (validateSessionKeyParams is public).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61407-c-05-in-credibleaccountmodule-the-validatesessionkeyparams-f_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61407PatchTest is Test {
    /// Same attack, patched module: the public validator call hits no function
    /// and reverts, so the 1000 GLUE never leaves the wallet.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes(""));
        e.run();

        assertEq(e.token().balanceOf(address(e)), 0, "caller received nothing");
        assertEq(e.token().balanceOf(address(e.wallet())), 0, "run() rolled back the mint");
        assertEq(e.module().sessionSpent(e.sessionKey()), 0, "session spent nothing");
        assertFalse(e.module().isSessionClaimed(e.sessionKey()), "session not claimed");

        Token token = e.token();
        Wallet wallet = e.wallet();
        CredibleAccountModule module = e.module();
        uint256 n = e.N();
        uint256 limit = e.LIMIT();

        token.mint(address(wallet), n);
        wallet.approve(token, address(module), n);
        module.enableSession(e.sessionKey(), address(wallet), limit);
        assertEq(token.balanceOf(address(wallet)), n, "wallet holds N");

        PackedUserOperation memory op =
            PackedUserOperation({sender: address(wallet), amount: n, signature: hex"01"});
        vm.prank(address(e));
        (bool ok,) = address(module).call(
            abi.encodeCall(ICredibleAccountModuleV1.validateSessionKeyParams, (e.sessionKey(), op))
        );

        assertFalse(ok, "old public validator is gone");
        assertEq(token.balanceOf(address(wallet)), n, "N stays in the wallet");
        assertEq(token.balanceOf(address(e)), 0, "caller still holds 0");
        assertEq(module.sessionSpent(e.sessionKey()), 0, "spent stays 0");
        assertFalse(module.isSessionClaimed(e.sessionKey()), "session still unclaimed");
    }

    /// An untrusted caller cannot reach the validator directly either.
    function test_patched_untrustedCallerCannotValidate() public {
        Token token = new Token("Glue", "GLUE", 18);
        Wallet wallet = new Wallet();
        CredibleAccountModule module = new CredibleAccountModule(token);
        token.mint(address(wallet), 1000 ether);
        wallet.approve(token, address(module), 1000 ether);
        module.enableSession(address(this), address(wallet), 100 ether);

        PackedUserOperation memory op =
            PackedUserOperation({sender: address(wallet), amount: 1000 ether, signature: hex"01"});
        (bool ok,) = address(module).call(
            abi.encodeCall(ICredibleAccountModuleV1.validateSessionKeyParams, (address(this), op))
        );

        assertFalse(ok, "old public validator is gone");
        assertEq(token.balanceOf(address(wallet)), 1000 ether, "N stays in the wallet");
        assertEq(token.balanceOf(address(this)), 0, "caller received nothing");
        assertEq(module.sessionSpent(address(this)), 0, "spent stays 0");
    }

    /// Internal validation still works: a harness standing in for validateUserOp
    /// can spend 100 GLUE from a session whose limit is 100.
    function test_patched_internalValidationStillSpends() public {
        Token token = new Token("Glue", "GLUE", 18);
        Wallet wallet = new Wallet();
        SessionValidatorHarness module = new SessionValidatorHarness(token);
        token.mint(address(wallet), 1000 ether);
        wallet.approve(token, address(module), 1000 ether);
        module.enableSession(address(this), address(wallet), 100 ether);

        PackedUserOperation memory op =
            PackedUserOperation({sender: address(wallet), amount: 100 ether, signature: hex"01"});
        bool ok = module.validateFromUserOp(address(this), op);

        assertTrue(ok, "internal validation succeeds");
        assertEq(token.balanceOf(address(wallet)), 900 ether, "wallet spent 100");
        assertEq(token.balanceOf(address(this)), 100 ether, "caller received 100");
        assertEq(module.sessionSpent(address(this)), 100 ether, "spent 100");
        assertTrue(module.isSessionClaimed(address(this)), "session claimed");
        assertEq(module.sessionLimit(address(this)), 100 ether, "limit unchanged");
    }
}
