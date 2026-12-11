// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the cross-chain payload carries an
// explicit `_refundAddress` chosen by the user, and DecentBridgeExecutor refunds that address
// instead of `from` (the source-chain adapter) - the fix Decent shipped in decent-bridge
// commits 7f734da and 092ad9d. The Exploit only plumbs the new payload field through.
import "../patch/src/test/30561-h-03-when-decentbridgeexecutorexecute-fails-funds-will-be-se.sol";

/// @dev A destination target that pulls part of the delivered WETH, as a swap / purchase would.
contract PullingTarget {
    MockWETH public immutable weth;

    constructor(MockWETH _weth) {
        weth = _weth;
    }

    function pull(uint256 amount) external {
        weth.transferFrom(msg.sender, address(this), amount);
    }
}

// Patch verification for finding 30561 (Decent H-03).
// The control (the refund lands on the phantom source-adapter address on the original code)
// is the PoC's own test, test/30561-h-03-when-decentbridgeexecutorexecute-fails-funds-will-be-se_exp.sol.
//
// Run offline: forge test --offline -vv
contract DecentRefundPatchTest is Test {
    uint256 constant AMOUNT = 10 ether;

    /// Same Exploit, same run(): the failed target call now refunds the user, so the run's own
    /// "refund to phantom" check no longer holds and the whole run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockWETH weth = e.weth();

        vm.expectRevert(bytes("refund to phantom"));
        e.run();

        assertEq(weth.balanceOf(address(e.sourceAdapter())), 0, "nothing sent to the phantom adapter address");
        assertEq(weth.balanceOf(address(e.executor())), 0, "executor holds nothing");
    }

    /// The same failing delivery, step by step outside the Exploit's revert: the full amount
    /// goes back to the user's refund address and nothing reaches the source-adapter address.
    function test_patched_failedCallRefundsUser() public {
        Exploit e = new Exploit();
        MockWETH weth = e.weth();
        address user = e.user();
        address adapter = address(e.sourceAdapter());

        bytes memory payload = e.sourceAdapter().makePayload(address(e.target()), user, false, bytes(""));
        (, address from, address to, address refundAddress, bool deliverEth, bytes memory callPayload) =
            abi.decode(payload, (uint8, address, address, address, bool, bytes));
        assertEq(from, adapter, "from is still the source adapter");
        assertEq(refundAddress, user, "payload carries the user's refund address");

        weth.mint(address(this), AMOUNT);
        weth.approve(address(e.executor()), AMOUNT);
        e.executor().execute(refundAddress, to, deliverEth, AMOUNT, callPayload);

        assertEq(weth.balanceOf(user), AMOUNT, "user refunded the full 10 WETH");
        assertEq(weth.balanceOf(adapter), 0, "phantom adapter address gets nothing");
        assertEq(weth.balanceOf(address(e.executor())), 0, "executor keeps nothing");
    }

    /// Honest flow: the target call succeeds and uses 4 WETH; the unused 6 WETH go back to the
    /// user's refund address (the success-path refund uses the same field).
    function test_patched_successfulCallRefundsRemainder() public {
        Exploit e = new Exploit();
        MockWETH weth = e.weth();
        address user = e.user();
        PullingTarget target = new PullingTarget(weth);

        bytes memory payload = e.sourceAdapter().makePayload(
            address(target), user, false, abi.encodeCall(PullingTarget.pull, (4 ether))
        );
        (,, address to, address refundAddress, bool deliverEth, bytes memory callPayload) =
            abi.decode(payload, (uint8, address, address, address, bool, bytes));

        weth.mint(address(this), AMOUNT);
        weth.approve(address(e.executor()), AMOUNT);
        e.executor().execute(refundAddress, to, deliverEth, AMOUNT, callPayload);

        assertEq(weth.balanceOf(address(target)), 4 ether, "target received what it pulled");
        assertEq(weth.balanceOf(user), 6 ether, "unused WETH refunded to the user");
        assertEq(weth.balanceOf(address(e.sourceAdapter())), 0, "nothing to the source adapter address");
        assertEq(weth.balanceOf(address(e.executor())), 0, "executor keeps nothing");
    }
}
