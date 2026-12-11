// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the cross-chain-collateral
// branch of LendStorage.borrowWithInterest matches a record on `destEid == currentEid`
// only, instead of also requiring `srcEid == currentEid` (never true for a cross-chain
// borrow). Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/58392-lend-cross-chain-collateral-is-miscalculated-in-borrowwithinterest.sol";

// Patch verification for Lend V2 finding 58392 (H-23).
// The control (the bug reproduces on the original code) is the PoC's own test,
// test/58392-lend-cross-chain-collateral-is-miscalculated-in-borrowwithinterest_exp.sol.
//
// Run (local deploy, no fork):
//   cd 58392-lend-cross-chain-collateral-is-miscalculated-in-borrowwithinterest_exp && forge test --offline -vv
contract Finding58392PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant BORROWER = address(0xB0B);
    address internal constant UNDERLYING = address(0xDEADBEEF);

    /// Same Exploit, same run(): the patched borrowWithInterest now reports the 100e18
    /// cross-chain debt, so the PoC's own `require(reportedDebt == 0)` check fails and the
    /// run reverts. No harm is booked to the SINK.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MarkerToken marker = e.marker();

        vm.expectRevert(bytes("bug not triggered: cross-chain debt should be miscounted as 0"));
        e.run();

        assertEq(marker.balanceOf(SINK), 0, "no uncloseable debt booked to SINK");
        assertEq(e.reportedDebt(), 0, "run() rolled back");
        assertFalse(e.repayReverted(), "run() rolled back");

        // Replay the same scenario step by step on the Exploit's own contracts and check
        // the harm itself: the debt is visible and the cross-chain repay guard passes.
        LendStorage lend = e.lend();
        MockLToken lToken = e.lToken();
        CoreRouter core = e.core();
        lend.setCurrentEid(2);
        lend.setLTokenUnderlying(address(lToken), UNDERLYING);
        lend.addCrossChainCollateral(BORROWER, UNDERLYING, _borrow(1, 2, 100e18, 1e18, address(lToken)));

        uint256 reported = lend.borrowWithInterest(BORROWER, address(lToken));
        emit log_named_uint("reported by patched borrowWithInterest", reported);
        assertEq(reported, 100e18, "cross-chain debt counted in full");
        core.repayCrossChain(BORROWER, address(lToken)); // does not revert
    }

    /// The patched branch still accrues interest per record and sums several
    /// cross-chain borrows held on this destination chain.
    function test_patched_crossChainDebtAccruesAndSums() public {
        MockLToken lToken = new MockLToken();
        LendStorage lend = new LendStorage();
        CoreRouter core = new CoreRouter(lend);
        lend.setCurrentEid(2);
        lend.setLTokenUnderlying(address(lToken), UNDERLYING);

        // Two cross-chain borrows landing on chain 2, from chains 1 and 3, taken at
        // different borrow indexes.
        lend.addCrossChainCollateral(BORROWER, UNDERLYING, _borrow(1, 2, 100e18, 1e18, address(lToken)));
        lend.addCrossChainCollateral(BORROWER, UNDERLYING, _borrow(3, 2, 50e18, 1.1e18, address(lToken)));

        lToken.setBorrowIndex(1.21e18);
        // 100e18 * 1.21 / 1.0 + 50e18 * 1.21 / 1.1 = 121e18 + 55e18
        uint256 reported = lend.borrowWithInterest(BORROWER, address(lToken));
        emit log_named_uint("two cross-chain borrows with interest", reported);
        assertEq(reported, 176e18, "both records counted, with interest");
        core.repayCrossChain(BORROWER, address(lToken)); // repay guard passes

        // A borrower with no cross-chain debt still reads 0 and cannot "repay".
        assertEq(lend.borrowWithInterest(address(0xA11CE), address(lToken)), 0, "no debt, no amount");
        vm.expectRevert(bytes("Borrowed amount is 0"));
        core.repayCrossChain(address(0xA11CE), address(lToken));
    }

    /// The crossChainBorrows branch (the source-chain ledger) is unchanged: on chain 1
    /// it still counts only borrows that originated there.
    function test_patched_sourceChainBranchUnchanged() public {
        MockLToken lToken = new MockLToken();
        LendStorage lend = new LendStorage();
        lend.setCurrentEid(1);
        lend.setLTokenUnderlying(address(lToken), UNDERLYING);

        // Write a crossChainBorrows record directly: the PoC's LendStorage has no setter
        // for it. Slot of crossChainBorrows[BORROWER][UNDERLYING] (mapping at slot 2).
        bytes32 arrSlot = keccak256(abi.encode(UNDERLYING, keccak256(abi.encode(BORROWER, uint256(2)))));
        vm.store(address(lend), arrSlot, bytes32(uint256(1))); // length 1
        bytes32 base = keccak256(abi.encode(arrSlot));
        vm.store(address(lend), base, bytes32(uint256(1))); // srcEid = 1 (this chain)
        vm.store(address(lend), bytes32(uint256(base) + 1), bytes32(uint256(2))); // destEid
        vm.store(address(lend), bytes32(uint256(base) + 2), bytes32(uint256(40e18))); // principle
        vm.store(address(lend), bytes32(uint256(base) + 3), bytes32(uint256(1e18))); // borrowIndex

        lToken.setBorrowIndex(1.5e18);
        assertEq(lend.borrowWithInterest(BORROWER, address(lToken)), 60e18, "source-chain borrow with interest");
    }

    function _borrow(uint256 src, uint256 dest, uint256 principle, uint256 index, address lToken)
        internal
        pure
        returns (LendStorage.Borrow memory)
    {
        return LendStorage.Borrow({
            srcEid: src,
            destEid: dest,
            principle: principle,
            borrowIndex: index,
            borrowedlToken: lToken,
            srcToken: UNDERLYING
        });
    }
}
