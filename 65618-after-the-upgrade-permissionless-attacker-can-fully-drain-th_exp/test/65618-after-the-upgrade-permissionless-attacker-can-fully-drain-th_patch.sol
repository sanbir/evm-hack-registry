// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TokenBridge reads its
// initialization flag from the slot the live bridge's original initialization wrote,
// as Linea restored by making TokenBridgeBase inherit Initializable again (commit
// 4882f33). In this model the bridge therefore comes up initialized, with Linea's
// admin (LINEA_ADMIN). Everything else, including the Exploit and its attack, is
// byte-for-byte the vulnerable file.
import "../patch/src/test/65618-after-the-upgrade-permissionless-attacker-can-fully-drain-th.sol";

// Patch verification for finding 65618 (Linea TokenBridge reinitialization after upgrade).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65618-after-the-upgrade-permissionless-attacker-can-fully-drain-th_exp.sol.
//
// Run offline: forge test --offline -vv
contract HonestMessageService {
    function relay(TokenBridge b, address token, uint256 amount, address recipient) external {
        b.completeBridging(token, amount, recipient, 1, "");
    }
}

contract LineaReinitDrainPatchTest is Test {
    uint256 constant LOCKED = 1000;

    /// Same attack, patched bridge: the attacker's initialize() reverts because the
    /// bridge is already initialized, so it never becomes admin and nothing is drained.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Token token = exploit.token();
        TokenBridge bridge = exploit.bridge();
        // Lock the bridge's funds outside run(): run()'s own mint is rolled back with the revert.
        token.mint(address(bridge), LOCKED);
        assertTrue(bridge.initialized(), "live initialization visible");
        assertEq(bridge.admin(), bridge.LINEA_ADMIN(), "Linea is admin");

        vm.expectRevert(bytes("initialized"));
        exploit.run();

        assertEq(token.balanceOf(address(bridge)), LOCKED, "bridge keeps all locked tokens");
        assertEq(token.balanceOf(address(exploit)), 0, "attacker got nothing");
        assertEq(bridge.admin(), bridge.LINEA_ADMIN(), "admin unchanged");
        assertEq(bridge.messageService(), address(0), "no message service installed");

        // The individual steps fail as well: no reinitialization, no admin call, no completion.
        vm.startPrank(address(exploit));
        vm.expectRevert(bytes("initialized"));
        bridge.initialize(address(exploit));
        vm.expectRevert();
        bridge.setMessageService(address(exploit));
        vm.expectRevert();
        bridge.completeBridging(address(token), LOCKED, address(exploit), 1, "");
        vm.stopPrank();
        assertEq(token.balanceOf(address(bridge)), LOCKED, "still locked");
    }

    /// The bridge still works for Linea: its admin sets the message service, and the
    /// message service completes a bridging that pays the recipient from the locked funds.
    function test_patched_adminAndMessagingStillWork() public {
        Exploit exploit = new Exploit();
        Token token = exploit.token();
        TokenBridge bridge = exploit.bridge();
        token.mint(address(bridge), LOCKED);

        HonestMessageService service = new HonestMessageService();
        vm.prank(bridge.LINEA_ADMIN());
        bridge.setMessageService(address(service));
        assertEq(bridge.messageService(), address(service), "service set by admin");

        address user = address(0xB0B);
        service.relay(bridge, address(token), 400, user);
        assertEq(token.balanceOf(user), 400, "recipient paid");
        assertEq(token.balanceOf(address(bridge)), LOCKED - 400, "bridge keeps the rest");

        // A stranger still cannot complete a bridging or change the service.
        vm.expectRevert();
        bridge.completeBridging(address(token), 1, address(this), 1, "");
        vm.expectRevert();
        bridge.setMessageService(address(this));
    }
}
