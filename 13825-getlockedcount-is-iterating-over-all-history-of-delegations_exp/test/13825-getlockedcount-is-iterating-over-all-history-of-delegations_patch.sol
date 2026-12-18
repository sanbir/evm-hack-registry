// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TokenState.getLockedCount returns
// the lockedTotal that delegate() already maintains instead of walking byHolder[holder],
// the O(1) precalculation SKALE shipped in skale-manager#92. Everything else is byte-for-byte
// the vulnerable file, including the Wallet's 40,000 gas lock check and the Exploit.
import "../patch/src/test/13825-getlockedcount-is-iterating-over-all-history-of-delegations.sol";

// Patch verification for finding 13825 (getLockedCount iterates over the whole delegation history).
// The control (the transfer's lock check runs out of gas on the original code) is the PoC's own
// test, test/13825-getlockedcount-is-iterating-over-all-history-of-delegations_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding13825PatchTest is Test {
    uint256 internal constant STIPEND = 40000;

    /// Same run, patched TokenState: the lock check fits in the 40,000 gas stipend, so the
    /// transfer is no longer blocked and the exploit's check that it was blocked reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        TokenState state = e.state();
        address sink = e.sink();
        assertEq(state.balanceOf(address(e)), e.N(), "setup: holder has 1000");

        vm.expectRevert(bytes("vulnerable transfer"));
        e.run();

        // The whole run was rolled back: the balances are as the constructor left them.
        assertEq(state.balanceOf(address(e)), e.N(), "holder still has 1000");
        assertEq(state.balanceOf(sink), 0, "sink untouched");

        // The harm is gone: with the same 48-entry history, the lock check succeeds inside the
        // same 40,000 gas stipend and reports nothing locked, so the full 1000 is transferable.
        (bool ok, bytes memory data) =
            address(state).call{gas: STIPEND}(abi.encodeCall(TokenState.getLockedCount, (address(e))));
        assertTrue(ok, "lock check fits in 40,000 gas");
        assertEq(abi.decode(data, (uint256)), 0, "nothing locked");

        // And the holder's own transfer through the Wallet now passes its lock check.
        Wallet wallet = e.wallet();
        uint256 n = e.N();
        vm.prank(address(e));
        assertTrue(wallet.tryTransfer(sink, n), "transfer allowed");

        console2.log("lock check gas, caller side, 48 delegations");
        console2.log(_lockGas(state, address(e)));
    }

    /// The patched lock still works: locked delegations are summed, unlocked ones are not, the
    /// Wallet refuses to move locked tokens, and a 503-entry history still fits the 40,000 gas check.
    function test_patched_lockedAmountStillEnforced() public {
        TokenState state = new TokenState();
        Wallet wallet = new Wallet(address(state));
        address sink = address(0xD00d);
        state.mint(address(this), 1000);

        state.delegate(address(this), 300, true);
        state.delegate(address(this), 200, false);
        state.delegate(address(this), 100, true);
        assertEq(state.getLockedCount(address(this)), 400, "300 + 100 locked, 200 unlocked not counted");

        uint256 gasShort = _lockGas(state, address(this));

        // 500 more unlocked delegations: same answer, and the check still fits the stipend
        // (_lockGas requires it); the original loop already ran out of it at 48 entries.
        for (uint256 i = 0; i < 500; ++i) {
            state.delegate(address(this), 1, false);
        }
        uint256 gasLong = _lockGas(state, address(this));
        assertEq(state.getLockedCount(address(this)), 400, "still 400 locked");
        assertLt(gasLong, STIPEND, "503 delegations fit in 40,000 gas");

        // The transfer's lock check: 600 free tokens may move, 601 may not.
        assertTrue(wallet.tryTransfer(sink, 600), "free balance transferable");
        assertFalse(wallet.tryTransfer(sink, 601), "locked tokens stay");
        assertTrue(wallet.tryTransferBounded(sink, 600), "bounded path moves 600");
        assertEq(state.balanceOf(sink), 600, "sink received 600");
        assertEq(state.balanceOf(address(this)), 400, "locked 400 remain");

        console2.log("lock check gas, caller side, 3 / 503 delegations");
        console2.log(gasShort);
        console2.log(gasLong);
    }

    /// Gas used by one getLockedCount call under the Wallet's 40,000 stipend (reverts if it does not fit).
    function _lockGas(TokenState state, address holder) internal returns (uint256 used) {
        uint256 g = gasleft();
        (bool ok,) = address(state).call{gas: STIPEND}(abi.encodeCall(TokenState.getLockedCount, (holder)));
        used = g - gasleft();
        require(ok, "lock check out of gas");
    }
}
