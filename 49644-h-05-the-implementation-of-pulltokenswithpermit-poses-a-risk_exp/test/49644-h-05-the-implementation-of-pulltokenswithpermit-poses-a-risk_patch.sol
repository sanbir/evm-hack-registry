// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultRouter no longer has
// pullTokensWithPermit, the fix BakerFi shipped in PR-23 (the PULL_TOKEN_WITH_PERMIT
// router command was removed). The Exploit sends the same calldata as before (it reaches
// the old selector through IVaultRouterV1, because the patched router no longer has it).
import {
    Exploit,
    PermitToken,
    VaultRouter
} from "../patch/src/test/49644-h-05-the-implementation-of-pulltokenswithpermit-poses-a-risk.sol";

// Patch verification for finding 49644 (pullTokensWithPermit lets any caller spend a
// user's permit). The control (the attack succeeds on the original code) is the PoC's own
// test, test/49644-h-05-the-implementation-of-pulltokenswithpermit-poses-a-risk_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49644PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant EXPLOIT = 0x15452EC016c4dc8c549E7fe6Ff4b26324Ea8b7A4;
    address internal constant VICTIM = 0x70997970C51812dc3A010C7d01b50e0d17dc79C8;

    function _deploy() internal returns (Exploit e) {
        vm.setNonce(ATTACKER, 1);
        vm.prank(ATTACKER);
        e = new Exploit();
        assertEq(address(e), EXPLOIT, "exploit address");
    }

    /// Same attack, patched router: the pull with the victim's permit hits no function and
    /// reverts, so the victim's 1000 BAKER never leave and nothing is swept.
    function test_patched_exploitBlocked() public {
        Exploit e = _deploy();
        PermitToken token = e.token();
        VaultRouter router = e.router();
        e.fundVictim(); // the victim already holds 1000 BAKER before the attack
        assertEq(token.balanceOf(VICTIM), 1000 ether, "setup: victim funded");

        vm.prank(ATTACKER);
        vm.expectRevert(bytes(""));
        e.run();

        assertEq(token.balanceOf(VICTIM), 1000 ether, "victim keeps 1000");
        assertEq(token.balanceOf(ATTACKER), 0, "attacker got nothing");
        assertEq(token.balanceOf(address(router)), 0, "nothing pulled into the router");
        assertEq(token.balanceOf(address(e)), 0, "nothing swept to the exploit");
        assertEq(token.nonces(VICTIM), 0, "victim's permit not consumed");
        assertEq(router.swept(), 0, "no sweep recorded");
    }

    /// Even if the attacker submits the victim's signature to the token directly, the
    /// router has no path that spends the resulting allowance: a sweep pays out nothing.
    function test_patched_leakedPermitCannotMoveFunds() public {
        Exploit e = _deploy();
        PermitToken token = e.token();
        VaultRouter router = e.router();
        e.fundVictim();

        vm.startPrank(ATTACKER);
        token.permit(VICTIM, address(router), 1000 ether, e.DEADLINE(), e.V(), e.R(), e.S());
        (bool ok,) = address(router).call(
            abi.encodeWithSignature(
                "pullTokensWithPermit(address,uint256,uint256,uint8,bytes32,bytes32)",
                VICTIM,
                1000 ether,
                e.DEADLINE(),
                e.V(),
                e.R(),
                e.S()
            )
        );
        assertFalse(ok, "old permit pull is gone");
        router.sweepTokens();
        vm.stopPrank();

        assertEq(router.swept(), 0, "sweep found nothing");
        assertEq(token.balanceOf(VICTIM), 1000 ether, "victim keeps 1000");
        assertEq(token.balanceOf(ATTACKER), 0, "attacker got nothing");
    }

    /// The router still serves honest users: tokens the user sends in are credited to the
    /// user's shares by deposit(), and sweepTokens() still returns a stray balance.
    function test_patched_depositAndSweepStillWork() public {
        Exploit e = _deploy();
        PermitToken token = e.token();
        VaultRouter router = e.router();
        e.fundVictim();

        vm.startPrank(VICTIM);
        token.transfer(address(router), 1000 ether);
        router.deposit();
        vm.stopPrank();
        assertEq(router.shares(VICTIM), 1000 ether, "victim credited 1000 shares");
        assertEq(token.balanceOf(address(router)), 1000 ether, "tokens held for the deposit");
        assertEq(token.balanceOf(ATTACKER), 0, "attacker got nothing");

        // A fresh router: a user who sent tokens by mistake sweeps them back.
        VaultRouter router2 = new VaultRouter(token);
        e.fundVictim();
        vm.startPrank(VICTIM);
        token.transfer(address(router2), 1000 ether);
        router2.sweepTokens();
        vm.stopPrank();
        assertEq(router2.swept(), 1000 ether, "sweep moved 1000");
        assertEq(token.balanceOf(VICTIM), 1000 ether, "victim got the stray 1000 back");
    }
}
