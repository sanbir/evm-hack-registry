// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LendStorage.borrowWithInterest()
// scales each cross-chain borrow by the borrow index of the lToken the debt was taken from
// (borrows[i].borrowedlToken, the destination lToken), not by the same-chain _lToken.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run().
import "../patch/src/test/58395-lend-cross-chain-debt-accrues-incorrectly.sol";

// Patch verification for finding 58395 (Lend H-26: cross-chain debt accrues incorrectly).
// The control (the debt is under-counted on the original code) is the PoC's own test,
// test/58395-lend-cross-chain-debt-accrues-incorrectly_exp.sol.
//
// Run offline: cd 58395-lend-cross-chain-debt-accrues-incorrectly_exp && forge test --offline -vv
contract CrossChainDebtPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched LendStorage: borrowWithInterest now reports the full 1500e18 debt,
    /// so the exploit's own check that only 1000e18 is reported fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        LendStorage vuln = exploit.vuln();
        MiniToken token = exploit.token();
        LToken localLToken = exploit.localLToken();
        LToken destLToken = exploit.destLToken();

        vm.expectRevert(bytes("unexpected reported debt"));
        exploit.run();

        // Nothing was hidden: no under-counted debt was recorded on the harm probe.
        assertEq(token.balanceOf(SINK), 0, "no hidden bad debt");
        assertEq(exploit.underCounted(), 0, "nothing under-counted");

        // Book the same cross-chain borrow the exploit records (1000e18 at index 1e18,
        // borrowed from the destination lToken) and read the debt the protocol now sees.
        vuln.pushCrossChainBorrow(
            address(exploit),
            address(token),
            LendStorage.Borrow({
                srcEid: 1,
                destEid: 2,
                principle: 1000e18,
                borrowIndex: 1e18,
                borrowedlToken: address(destLToken),
                srcToken: address(token)
            })
        );
        uint256 reported = vuln.borrowWithInterest(address(exploit), address(localLToken));
        emit log_named_uint("reported debt (patched)", reported);
        assertEq(reported, 1500e18, "full destination-accrued debt is counted");
        assertEq(reported, (1000e18 * destLToken.borrowIndex()) / 1e18, "equals true debt");
    }

    /// Honest flows still work: several cross-chain borrows from different destination
    /// lTokens are each scaled by their own index and summed; records that did not
    /// originate here are skipped.
    function test_patched_debtSumsPerDestinationIndex() public {
        MiniToken token = new MiniToken();
        LToken local = new LToken(1.1e18);
        LToken destA = new LToken(1.5e18);
        LToken destB = new LToken(1.2e18);
        LendStorage s = new LendStorage(1);
        s.setLTokenToUnderlying(address(local), address(token));
        address alice = makeAddr("alice");

        // 1000 borrowed on chain 2 at index 1.0 (now 1.5) -> 1500
        s.pushCrossChainBorrow(alice, address(token), LendStorage.Borrow(1, 2, 1000e18, 1e18, address(destA), address(token)));
        // 600 borrowed on chain 3 at index 1.0 (now 1.2) -> 720
        s.pushCrossChainBorrow(alice, address(token), LendStorage.Borrow(1, 3, 600e18, 1e18, address(destB), address(token)));
        // record that originated on another chain: not counted here
        s.pushCrossChainBorrow(alice, address(token), LendStorage.Borrow(5, 2, 999e18, 1e18, address(destA), address(token)));

        uint256 debt = s.borrowWithInterest(alice, address(local));
        emit log_named_uint("alice cross-chain debt", debt);
        assertEq(debt, 1500e18 + 720e18, "each borrow scaled by its own destination index");

        // A borrower with no cross-chain records owes nothing.
        assertEq(s.borrowWithInterest(makeAddr("bob"), address(local)), 0, "no records, no debt");
    }
}
