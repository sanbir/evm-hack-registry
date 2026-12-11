// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _validateSingleCall now takes the
// signing session key and, for claim(), requires the sessionKey argument to equal it, the fix
// Etherspot shipped (fixes-review commit 4d4babe). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/62848-h-01-sessionkey-owner-can-impersonate-another-session-key-ow.sol";

// Patch verification for finding 62848 (Shieldify H-01, Etherspot CredibleAccountModule).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62848-h-01-sessionkey-owner-can-impersonate-another-session-key-ow_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62848PatchTest is Test {
    address constant RECIPIENT = 0x2222222222222222222222222222222222222222;

    /// Same attack, patched module: SK2's claim naming SK1 fails validation, so run() reverts
    /// on its own `require(validated, ...)` and SK1's session is never spent.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        CredibleAccountModule module = e.module();

        vm.expectRevert(bytes("SK2 validation passed"));
        e.run();

        // The revert rolls back everything run() did: no CLAIM reached SK2's recipient.
        assertEq(token.balanceOf(RECIPIENT), 0, "recipient got nothing");
        assertFalse(e.validated(), "not validated");
        assertEq(module.sessionBalance(e.sk1()), 0, "sk1 never credited in the reverted run");

        // Replay the same setup step by step (no revert) to show the harm directly:
        // validation rejects SK2's claim of SK1 and SK1 keeps its 1000 CLAIM.
        SmartWallet wallet = e.wallet();
        module.setWallet(address(wallet));
        module.addSession(e.sk1());
        module.addSession(e.sk2());
        token.mint(address(module), 1000 ether);
        module.credit(e.sk1(), 1000 ether);
        bytes memory cd = module.buildClaim(e.sk1(), RECIPIENT);
        assertFalse(module.validateUserOp(e.sk2(), cd), "SK2 cannot validate a claim of SK1");
        assertEq(module.sessionBalance(e.sk1()), 1000 ether, "SK1 session intact");
        assertEq(token.balanceOf(address(module)), 1000 ether, "module still holds SK1's CLAIM");
        assertEq(token.balanceOf(RECIPIENT), 0, "recipient got nothing");
    }

    /// Honest flow still works: SK1 signs a claim of its own session, validation passes, the
    /// wallet executes it and SK1's 1000 CLAIM goes to the recipient. approve() is unaffected.
    function test_patched_ownSessionClaimStillWorks() public {
        MockToken token = new MockToken();
        CredibleAccountModule module = new CredibleAccountModule(token, address(0));
        SmartWallet wallet = new SmartWallet(module);
        address sk1 = address(0xBEEF);
        address sk2 = address(0xCAFE);
        module.setWallet(address(wallet));
        module.addSession(sk1);
        module.addSession(sk2);
        token.mint(address(module), 1000 ether);
        module.credit(sk1, 1000 ether);

        bytes memory cd = module.buildClaim(sk1, RECIPIENT);
        assertTrue(module.validateUserOp(sk1, cd), "SK1 validates its own claim");
        wallet.execute(cd);
        assertEq(token.balanceOf(RECIPIENT), 1000 ether, "recipient paid");
        assertEq(module.sessionBalance(sk1), 0, "sk1 session consumed by its owner");

        // A key that is not a session of the wallet is still rejected.
        assertFalse(module.validateUserOp(address(0xDEAD), module.buildClaim(address(0xDEAD), RECIPIENT)));

        // approve() keeps its existing path: accepted for a registered session key.
        bytes memory approveCd = bytes.concat(
            bytes20(address(token)), bytes32(uint256(0)), abi.encodeWithSelector(IERC20.approve.selector, address(module), 1)
        );
        assertTrue(module.validateUserOp(sk2, approveCd), "approve still validates");
    }
}
