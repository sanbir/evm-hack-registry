// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): distributeBorrowerLend sizes the
// LEND reward with the new borrowWithInterestExecutedHere() (crossChainCollaterals whose
// destEid is this chain) instead of borrowWithInterest() (crossChainBorrows), as the audit
// recommends. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/58381-lend-incorrect-lend-reward-distribution-for-cross-chain-borrows.sol";

// Patch verification for finding 58381 (Lend-V2 H-12: LEND rewards sized from the wrong
// cross-chain borrows). The control (the mis-distribution happens on the original code) is
// the PoC's own test, test/58381-lend-incorrect-lend-reward-distribution-for-cross-chain-borrows_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58381PatchTest is Test {
    address internal constant ALICE = address(0xA11CE);

    /// Same run, patched LendStorage: Alice (borrow executed here) accrues 10,000 LEND, Bob
    /// (borrow only originated here) accrues 0, so the run's check that Alice got nothing
    /// reverts and no LEND leaves the pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken lend = e.lend();
        LendStorage ls = e.lendStorage();
        Distributor dist = e.distributor();
        LToken lToken = e.lToken();

        vm.expectRevert(bytes("real borrower unexpectedly rewarded"));
        e.run();

        // Rolled back: the attacker holds no LEND, the pool keeps all 20,000.
        assertEq(lend.balanceOf(address(e)), 0, "attacker got no LEND");
        assertEq(lend.balanceOf(address(dist)), 20_000e18, "pool intact");
        assertEq(ls.lendAccrued(address(e)), 0, "nothing accrued to Bob");

        // The same distribution the run performs, done by the authorized caller (the Exploit
        // deployed LendStorage), now credits the real borrower and not the originator.
        vm.startPrank(address(e));
        ls.distributeBorrowerLend(address(lToken), ALICE);
        ls.distributeBorrowerLend(address(lToken), address(e));
        vm.stopPrank();
        assertEq(ls.lendAccrued(ALICE), 10_000e18, "Alice accrues for her 10,000 borrowed here");
        assertEq(ls.lendAccrued(address(e)), 0, "Bob accrues nothing here");

        assertEq(dist.claim(address(e)), 0, "Bob claims 0");
        assertEq(dist.claim(ALICE), 10_000e18, "Alice claims 10,000");
        assertEq(lend.balanceOf(address(e)), 0, "attacker still holds 0 LEND");
        assertEq(lend.balanceOf(ALICE), 10_000e18, "Alice holds her reward");
        assertEq(lend.balanceOf(address(dist)), 10_000e18, "pool keeps the other 10,000");
        emit log_named_uint("alice LEND (real borrower)", lend.balanceOf(ALICE));
        emit log_named_uint("bob   LEND (non-borrower)", lend.balanceOf(address(e)));
    }

    /// The patched reward sizing counts every borrow executed on this chain, with interest,
    /// skips debt executed elsewhere, and does not change borrowWithInterest (still used for
    /// the debt/liquidity side). A second distribution at the same index adds nothing.
    function test_patched_rewardsTrackBorrowsExecutedHere() public {
        MiniToken token = new MiniToken();
        LToken lToken = new LToken();
        Lendtroller troller = new Lendtroller();
        LendStorage ls = new LendStorage(address(troller), 1); // this test is the authorized caller
        ls.setLTokenToUnderlying(address(lToken), address(token));

        address carol = address(0xCA401);
        address dave = address(0xDA4E);
        // Carol: two borrows executed here (collateral on chains 2 and 3); the second has
        // accrued 2x interest since it was taken (record index 0.5e18 vs current 1e18).
        ls.addCrossChainCollateral(carol, address(token), _borrow(2, 1, 1_000e18, 1e18, lToken, token));
        ls.addCrossChainCollateral(carol, address(token), _borrow(3, 1, 500e18, 5e17, lToken, token));
        // A collateral record for a borrow executed on another chain is not counted here.
        ls.addCrossChainCollateral(carol, address(token), _borrow(2, 3, 7_000e18, 1e18, lToken, token));
        // Dave: debt originated here, executed on chain 2.
        ls.addCrossChainBorrow(dave, address(token), _borrow(1, 2, 4_000e18, 1e18, lToken, token));

        assertEq(ls.borrowWithInterestExecutedHere(carol, address(lToken)), 2_000e18, "1,000 + 500 * 2");
        assertEq(ls.borrowWithInterestExecutedHere(dave, address(lToken)), 0, "executed elsewhere");
        assertEq(ls.borrowWithInterest(dave, address(lToken)), 4_000e18, "debt view unchanged");

        ls.distributeBorrowerLend(address(lToken), carol);
        ls.distributeBorrowerLend(address(lToken), dave);
        assertEq(ls.lendAccrued(carol), 2_000e18, "one LEND per unit borrowed here");
        assertEq(ls.lendAccrued(dave), 0, "no LEND for debt executed elsewhere");
        assertEq(ls.lendBorrowerIndex(address(lToken), carol), 2e36, "index advanced");

        ls.distributeBorrowerLend(address(lToken), carol);
        assertEq(ls.lendAccrued(carol), 2_000e18, "no double count at the same index");
    }

    function _borrow(uint256 src, uint256 dest, uint256 principle, uint256 index, LToken lToken, MiniToken token)
        internal
        pure
        returns (LendStorage.Borrow memory)
    {
        return LendStorage.Borrow({
            srcEid: src,
            destEid: dest,
            principle: principle,
            borrowIndex: index,
            borrowedlToken: address(lToken),
            srcToken: address(token)
        });
    }
}
