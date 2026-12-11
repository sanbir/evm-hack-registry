// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): distributeBorrowerLend sizes the
// LEND reward from borrowWithInterestExecutedHere (crossChainCollaterals rows with
// destEid == this chain) plus same-chain debt, instead of borrowWithInterest (crossChainBorrows).
// Everything else, including the Exploit and the attack it runs, is the vulnerable file.
import "../patch/src/test/58381-h-12-incorrect-lend-reward-distribution-for-cross-chain-borr.sol";

// Patch verification for finding 58381 (LEND H-12, Sherlock issue 669).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58381-h-12-incorrect-lend-reward-distribution-for-cross-chain-borr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58381PatchTest is Test {
    address constant ALICE = address(0xA11CE);
    address constant BOB = address(0xB0B);
    address constant UNDERLYING = address(0xA0);

    /// Same attack, patched LendStorage: Bob's originated-here borrow no longer earns LEND,
    /// so the Exploit's own `require(bobLend == 10000e18, "bob")` fails and run() reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LendStorage store = e.store();
        MiniToken lend = e.lend();

        vm.expectRevert(bytes("bob"));
        e.run();

        // Nothing was minted or accrued to Bob (the Exploit), and no LEND exists at all.
        assertEq(lend.balanceOf(address(e)), 0, "Bob holds no LEND");
        assertEq(store.lendAccrued(address(e)), 0, "Bob accrued nothing");
        assertEq(e.bobLend(), 0, "bobLend unset");
    }

    /// The same two positions, stepped through by hand on the patched code: Bob (debt executed
    /// on the other chain) accrues 0, Alice (debt executed here) accrues and claims 10000 LEND.
    function test_patched_rewardsFollowDebtExecutedHere() public {
        (MiniToken lend, LToken lToken, LendStorage store) = _deploy();
        store.addCrossChainBorrow(BOB, UNDERLYING, _row(1, 2, 10000e18, address(lToken)));
        store.addCrossChainCollateral(ALICE, UNDERLYING, _row(2, 1, 10000e18, address(lToken)));

        // borrowWithInterest is unchanged (still used for liquidity elsewhere): Bob 10000, Alice 0.
        assertEq(store.borrowWithInterest(BOB, address(lToken)), 10000e18, "borrowWithInterest unchanged");
        assertEq(store.borrowWithInterestExecutedHere(BOB, address(lToken)), 0, "Bob: nothing executed here");
        assertEq(store.borrowWithInterestExecutedHere(ALICE, address(lToken)), 10000e18, "Alice: 10000 executed here");

        store.distributeBorrowerLend(address(lToken), BOB);
        store.distributeBorrowerLend(address(lToken), ALICE);
        assertEq(store.lendAccrued(BOB), 0, "Bob accrues 0");
        assertEq(store.lendAccrued(ALICE), 10000e18, "Alice accrues 10000 LEND");

        assertEq(store.claim(ALICE), 10000e18, "Alice claims");
        assertEq(lend.balanceOf(ALICE), 10000e18, "Alice minted 10000 LEND");
        assertEq(store.claim(BOB), 0, "Bob claims 0");
        assertEq(lend.balanceOf(BOB), 0, "Bob minted nothing");

        // A second distribution at the same index adds nothing.
        store.distributeBorrowerLend(address(lToken), ALICE);
        assertEq(store.lendAccrued(ALICE), 0, "no double accrual");
    }

    /// Rows executed elsewhere are excluded; several executed-here rows are summed.
    function test_patched_executedHereSumsOnlyThisChain() public {
        (, LToken lToken, LendStorage store) = _deploy();
        store.addCrossChainCollateral(ALICE, UNDERLYING, _row(2, 1, 3000e18, address(lToken)));
        store.addCrossChainCollateral(ALICE, UNDERLYING, _row(3, 1, 2000e18, address(lToken)));
        store.addCrossChainCollateral(ALICE, UNDERLYING, _row(2, 3, 5000e18, address(lToken)));
        assertEq(store.borrowWithInterestExecutedHere(ALICE, address(lToken)), 5000e18, "3000 + 2000 executed here");

        store.distributeBorrowerLend(address(lToken), ALICE);
        assertEq(store.lendAccrued(ALICE), 5000e18, "accrual on 5000");
    }

    function _deploy() internal returns (MiniToken lend, LToken lToken, LendStorage store) {
        lend = new MiniToken();
        lToken = new LToken();
        store = new LendStorage(lend, lToken, UNDERLYING);
        lend.setMinter(address(store));
    }

    function _row(uint256 src, uint256 dest, uint256 principle, address lToken)
        internal
        pure
        returns (LendStorage.Borrow memory)
    {
        return LendStorage.Borrow({
            srcEid: src,
            destEid: dest,
            principle: principle,
            borrowIndex: 1e18,
            borrowedlToken: lToken,
            srcToken: UNDERLYING
        });
    }
}
