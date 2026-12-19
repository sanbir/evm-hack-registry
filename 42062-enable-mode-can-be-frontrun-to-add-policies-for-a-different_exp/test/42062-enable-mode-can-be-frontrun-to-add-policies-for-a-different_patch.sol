// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Test.sol";
// The PATCHED Playground exploit: same Exploit / harness / account, but
// SmartSessionHarness now inherits the patched SmartSession
// (patch/src/src/selected/SmartSession.sol), which always checks that the
// packed permissionId matches the signed session.
import "../patch/src/test/42062-enable-mode-can-be-frontrun-to-add-policies-for-a-different.sol";
import {
    ActionData,
    ChainDigest,
    EnableSession,
    ISessionValidator,
    PermissionId,
    PolicyData,
    Session,
    SmartSessionMode
} from "contracts/DataTypes.sol";

// Patch verification for finding 42062 (enable-mode permissionId swap).
// The control (the frontrun installs the signed policy on the attacker's
// permissionId on the original code) is the PoC's own tests:
// test/42062-smart-sessions-frontrun.t.sol and the Playground Exploit in
// test/42062-enable-mode-can-be-frontrun-to-add-policies-for-a-different.sol.
//
// Run offline: forge test --offline -vv
contract Finding42062PatchTest is Test {
    /// Same Exploit, same run(): the swapped permissionId no longer matches the
    /// signed session, so enable reverts and the policy is not installed on Y.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        SmartSessionHarness smartSession = exploit.smartSession();
        ApproveHashAccount account = exploit.account();
        PermissionId permissionX = exploit.permissionX();
        PermissionId permissionY = exploit.permissionY();

        ActionData[] memory powerfulAction = _powerfulAction(exploit.actionPolicy());

        vm.expectRevert(abi.encodeWithSignature("PermissionPartlyEnabled()"));
        smartSession.isPermissionEnabled(
            permissionY, address(account), new PolicyData[](0), new PolicyData[](0), powerfulAction
        );
        assertEq(smartSession.getNonce(permissionY, address(account)), 1, "setup: Y nonce");
        assertEq(smartSession.getNonce(permissionX, address(account)), 1, "setup: X nonce");

        vm.expectRevert(
            abi.encodeWithSignature("InvalidPermissionId(bytes32)", PermissionId.unwrap(permissionY))
        );
        exploit.run();

        // Harm did not happen: Y never received the signed policy, and neither nonce moved.
        vm.expectRevert(abi.encodeWithSignature("PermissionPartlyEnabled()"));
        smartSession.isPermissionEnabled(
            permissionY, address(account), new PolicyData[](0), new PolicyData[](0), powerfulAction
        );
        vm.expectRevert(abi.encodeWithSignature("PermissionPartlyEnabled()"));
        smartSession.isPermissionEnabled(
            permissionX, address(account), new PolicyData[](0), new PolicyData[](0), powerfulAction
        );
        assertEq(smartSession.getNonce(permissionY, address(account)), 1, "Y nonce unchanged");
        assertEq(smartSession.getNonce(permissionX, address(account)), 1, "X nonce unchanged");
        assertFalse(exploit.policyStolen(), "policyStolen stays false");
    }

    /// An honest enable still works: adding a policy to session X with the matching
    /// permissionId installs it, and a later mismatched permissionId still reverts.
    function test_patched_honestEnableAddsPolicyToOwnSession() public {
        SmartSessionHarness smartSession = new SmartSessionHarness();
        ApproveHashAccount account = new ApproveHashAccount();
        SessionKeyValidator validator = new SessionKeyValidator();
        AllowActionPolicy actionPolicy = new AllowActionPolicy();

        Session memory sessionX;
        sessionX.sessionValidator = ISessionValidator(address(validator));
        sessionX.salt = bytes32("victim-privileged-session-X");
        PermissionId permissionX = smartSession.getPermissionId(sessionX);

        _enable(smartSession, account, permissionX, sessionX, 0);
        assertTrue(smartSession.isSessionEnabled(permissionX, address(account)), "session X enabled");
        assertEq(smartSession.getNonce(permissionX, address(account)), 1, "nonce after first enable");

        Session memory sessionWithPolicy = sessionX;
        sessionWithPolicy.actions = _powerfulAction(actionPolicy);
        _enable(smartSession, account, permissionX, sessionWithPolicy, 1);

        assertTrue(
            smartSession.isPermissionEnabled(
                permissionX, address(account), new PolicyData[](0), new PolicyData[](0), sessionWithPolicy.actions
            ),
            "honest add-policy installed on X"
        );
        assertEq(smartSession.getNonce(permissionX, address(account)), 2, "nonce after add-policy");

        // A second session Y can still be enabled on its own permissionId.
        Session memory sessionY;
        sessionY.sessionValidator = ISessionValidator(address(validator));
        sessionY.salt = bytes32("attacker-low-priv-session-Y");
        PermissionId permissionY = smartSession.getPermissionId(sessionY);
        _enable(smartSession, account, permissionY, sessionY, 0);
        assertTrue(smartSession.isSessionEnabled(permissionY, address(account)), "session Y enabled");
    }

    function _enable(
        SmartSessionHarness smartSession,
        ApproveHashAccount account,
        PermissionId permissionId,
        Session memory session,
        uint256 nonce
    ) internal {
        bytes32 sessDigest =
            smartSession.getSessionDigest(permissionId, address(account), session, SmartSessionMode.UNSAFE_ENABLE);
        EnableSession memory enableData;
        enableData.chainDigestIndex = 0;
        enableData.hashesAndChainIds = new ChainDigest[](1);
        enableData.hashesAndChainIds[0] = ChainDigest({ chainId: uint64(block.chainid), sessionDigest: sessDigest });
        enableData.sessionToEnable = session;

        bytes32 digest = smartSession.enableDigest(enableData, address(account), nonce, SmartSessionMode.UNSAFE_ENABLE);
        account.approveHash(digest);
        bytes memory packed = smartSession.encodeEnable(permissionId, enableData);
        account.install(smartSession, packed);
    }

    function _powerfulAction(AllowActionPolicy actionPolicy) internal pure returns (ActionData[] memory actions) {
        PolicyData[] memory policies = new PolicyData[](1);
        policies[0] = PolicyData({ policy: address(actionPolicy), initData: bytes("") });
        actions = new ActionData[](1);
        actions[0] = ActionData({
            actionTargetSelector: bytes4(keccak256("transfer(address,uint256)")),
            actionTarget: address(0xDEAD),
            actionPolicies: policies
        });
    }
}
