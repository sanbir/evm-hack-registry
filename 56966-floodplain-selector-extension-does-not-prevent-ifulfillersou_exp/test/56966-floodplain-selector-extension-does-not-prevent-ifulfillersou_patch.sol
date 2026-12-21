// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FloodPlain.execute
// rejects the singular IFulfiller.sourceConsideration extension as well as
// SELECTOR_EXTENSION and permit2. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/56966-floodplain-selector-extension-does-not-prevent-ifulfillersou.sol";

/// Benign hook target used by the functionality test. The selector extension is
/// neither the plural SELECTOR_EXTENSION nor the singular sourceConsideration hash.
contract BenignHook {
    uint256 public lastAmount;

    function ping(bytes28, uint256 amount) external {
        lastAmount = amount;
    }
}

// Patch verification for finding 56966 (FloodPlain hook misses sourceConsideration).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/56966-floodplain-selector-extension-does-not-prevent-ifulfillersou_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56966PatchTest is Test {
    /// Same attack, patched FloodPlain: execute reverts on the singular extension,
    /// so the fulfiller is never called and keeps its inventory.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset token = e.token();
        Fulfiller victim = e.victim();
        FloodPlain flood = e.flood();

        vm.expectRevert(bytes("MALICIOUS_CALL"));
        e.run();

        // run() mints inside the reverted call, so reconstruct the funded attack
        // and show the same hook calldata cannot move the 500.
        token.mint(address(victim), 500);
        bytes28 singular = bytes28(keccak256("IFulfiller.sourceConsideration"));
        bytes memory data = abi.encodeWithSelector(
            Fulfiller.sourceConsideration.selector, singular, address(e), uint256(500)
        );
        vm.expectRevert(bytes("MALICIOUS_CALL"));
        flood.execute(address(victim), data);

        assertEq(token.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(token.balanceOf(address(victim)), 500, "victim keeps 500");
        assertEq(token.balanceOf(address(flood)), 0, "flood holds nothing");
    }

    /// Honest hooks still run: a benign target is called, the plural extension
    /// and permit2 stay blocked, and a FloodPlain-only fulfiller call still pays.
    function test_patched_benignHookAndFulfillerStillWork() public {
        Asset token = new Asset();
        FloodPlain flood = new FloodPlain(address(0xBEEF));
        Fulfiller victim = new Fulfiller(token, address(flood));
        BenignHook hook = new BenignHook();

        bytes memory ping = abi.encodeWithSelector(BenignHook.ping.selector, bytes28(uint224(1)), uint256(7));
        flood.execute(address(hook), ping);
        assertEq(hook.lastAmount(), 7, "benign hook ran");
        assertEq(flood.lastExtension(), bytes28(uint224(1)), "extension recorded");

        bytes memory plural = abi.encodeWithSelector(
            Fulfiller.sourceConsideration.selector, flood.SELECTOR_EXTENSION(), address(this), uint256(1)
        );
        vm.expectRevert(bytes("MALICIOUS_CALL"));
        flood.execute(address(victim), plural);

        vm.expectRevert(bytes("MALICIOUS_CALL"));
        flood.execute(address(0xBEEF), ping);

        token.mint(address(victim), 500);
        bytes28 singular = bytes28(keccak256("IFulfiller.sourceConsideration"));
        vm.prank(address(flood));
        victim.sourceConsideration(singular, address(this), 200);
        assertEq(token.balanceOf(address(this)), 200, "fulfiller still pays FloodPlain");
        assertEq(token.balanceOf(address(victim)), 300, "remainder stays on the fulfiller");
    }
}
