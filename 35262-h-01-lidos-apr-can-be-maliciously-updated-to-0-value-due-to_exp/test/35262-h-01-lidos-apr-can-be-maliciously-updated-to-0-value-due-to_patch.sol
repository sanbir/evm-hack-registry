// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LidoAllocator.updateLidoValues()
// samples only when block.timestamp - lastTs > getLidoUpdateTolerance, the same check
// getBaseAprWithUpdate() already has (the finding's recommended mitigation). Everything else,
// including the Exploit and the attack it runs, is the vulnerable file unchanged.
import {
    Exploit,
    Terms,
    Lido,
    LidoAllocator,
    Pool
} from "../patch/src/test/35262-h-01-lidos-apr-can-be-maliciously-updated-to-0-value-due-to.sol";

// Patch verification for finding 35262 (Gondi H-01, Lido APR overwritten with 0).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/35262-h-01-lidos-apr-can-be-maliciously-updated-to-0-value-due-to_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35262PatchTest is Test {
    address constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address constant EXPLOIT = 0x8F7a45eBDe059392E46A46DCc14AB24681A961Ea;

    uint256 private constant _BPS = 10000;
    uint256 private constant _SECONDS_PER_YEAR = 365 days;

    function _lastTs() internal view returns (uint96) {
        uint256 nowTs = block.timestamp;
        uint256 last = nowTs > Terms.WINDOW ? nowTs - Terms.WINDOW : 0;
        return uint96(last);
    }

    /// Same exploit, same calls, patched allocator: updateLidoValues inside the tolerance does not
    /// sample, the stored APR stays 1000 bps, and the run's require(apr == 0) reverts with "apr".
    function test_patched_exploitBlocked() public {
        vm.prank(ATTACKER);
        Exploit e = new Exploit();
        assertEq(address(e), EXPLOIT, "exploit address");
        LidoAllocator allocator = e.allocator();
        Pool pool = e.pool();

        vm.expectRevert(bytes("apr"));
        e.run();

        assertEq(e.poolReverted(), 0, "pool call never failed");
        assertEq(e.aprAfter(), 0, "run rolled back");

        // Replay the attack's steps one by one against the same patched contracts.
        allocator.seed(_lastTs(), Terms.APR_BEFORE);
        assertEq(allocator.getBaseAprWithUpdate(), Terms.APR_BEFORE, "quote before");
        (uint96 tsBefore, uint144 rateBefore,) = allocator.getLidoData();

        allocator.updateLidoValues(); // the attack call: a no-op inside the tolerance

        (uint96 tsAfter, uint144 rateAfter, uint16 aprAfter) = allocator.getLidoData();
        emit log_named_uint("stored apr after updateLidoValues", aprAfter);
        assertEq(aprAfter, Terms.APR_BEFORE, "APR not zeroed");
        assertEq(tsAfter, tsBefore, "lastTs unchanged");
        assertEq(rateAfter, rateBefore, "share rate unchanged");

        // The pool can still validate an offer at the real 1000 bps.
        uint256 quoted = pool.validateOffer();
        emit log_named_uint("pool quote", quoted);
        assertEq(quoted, Terms.APR_BEFORE, "pool quote");
        assertEq(pool.quotedApr(), Terms.APR_BEFORE, "quote recorded");
    }

    /// The keeper path still works: once the tolerance has passed and stETH has rebased,
    /// updateLidoValues records the new APR and the pool quotes it.
    function test_patched_updateAfterToleranceRecordsRebaseApr() public {
        vm.warp(1_700_000_000);
        Lido lido = new Lido();
        LidoAllocator allocator = new LidoAllocator(lido, Terms.TOLERANCE);
        Pool pool = new Pool(allocator);
        allocator.seed(uint96(block.timestamp), Terms.APR_BEFORE);
        (, uint144 oldRate,) = allocator.getLidoData();

        // A daily rebase of +0.01%: pooledEther (slot 0) 1_000_000 -> 1_000_100 ether.
        uint256 elapsed = Terms.TOLERANCE + 1;
        vm.warp(block.timestamp + elapsed);
        vm.store(address(lido), bytes32(uint256(0)), bytes32(uint256(1_000_100 ether)));
        uint256 newRate = lido.getTotalPooledEther() * 1e27 / lido.getTotalShares();
        uint256 expected = (_BPS * _SECONDS_PER_YEAR * (newRate - oldRate)) / oldRate / elapsed;

        allocator.updateLidoValues();

        (uint96 lastTs, uint144 rate, uint16 apr) = allocator.getLidoData();
        emit log_named_uint("apr after rebase", apr);
        assertEq(apr, expected, "apr from the rebase");
        assertEq(apr, 364, "about 3.65% a year");
        assertEq(rate, newRate, "share rate stored");
        assertEq(lastTs, block.timestamp, "lastTs advanced");
        assertEq(pool.validateOffer(), expected, "pool quotes the new apr");

        // A second call right after is now inside the tolerance and leaves the sample alone.
        vm.warp(block.timestamp + Terms.WINDOW);
        allocator.updateLidoValues();
        (, , uint16 aprLater) = allocator.getLidoData();
        assertEq(aprLater, expected, "no zero overwrite");
    }
}
