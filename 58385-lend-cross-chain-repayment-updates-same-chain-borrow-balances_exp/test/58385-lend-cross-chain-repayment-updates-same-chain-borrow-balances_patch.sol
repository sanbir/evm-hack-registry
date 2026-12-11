// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CoreRouter.repayBorrowInternal
// updates the same-chain borrowBalance record only when `_isSameChain` is true, the
// mitigation of Sherlock Lend issue #782. Everything else, including the Exploit and the
// attack it runs, is byte-for-byte the vulnerable file.
import "../patch/src/test/58385-lend-cross-chain-repayment-updates-same-chain-borrow-balances.sol";

// Patch verification for finding 58385 (Lend H-16). The control (the attack succeeds on the
// original code) is the PoC's own test,
// test/58385-lend-cross-chain-repayment-updates-same-chain-borrow-balances_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58385PatchTest is Test {
    address constant ALICE = address(0xA11CE);
    address constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched router: the 30e18 cross-chain repay leaves Alice's 100e18
    /// same-chain debt in place, so the PoC's own "debt wiped" check reverts and the
    /// whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LendStorage ls = e.lendStorage();
        LToken lt = e.lToken();
        MiniToken token = e.token();

        vm.expectRevert(bytes("same-chain debt not wiped"));
        e.run();

        assertEq(ls.getBorrowBalance(ALICE, address(lt)).amount, 100e18, "same-chain debt intact");
        assertEq(token.balanceOf(SINK), 0, "no lender loss materialized");
        assertEq(lt.totalBorrows(), 130e18, "run rolled back");
    }

    /// The harm itself, without the PoC's final require: repay exactly the 30e18
    /// cross-chain debt through the patched router and check what is left on the books.
    function test_patched_crossChainRepayKeepsSameChainDebt() public {
        Exploit e = new Exploit();
        LendStorage ls = e.lendStorage();
        LToken lt = e.lToken();
        MiniToken token = e.token();
        CoreRouter router = e.coreRouter();

        token.mint(address(this), 30e18);
        token.approve(address(router), type(uint256).max);
        router.repayBorrow(ALICE, address(this), 30e18, address(lt), false);

        emit log_named_uint("same-chain debt after cross-chain repay", ls.getBorrowBalance(ALICE, address(lt)).amount);
        assertEq(ls.getBorrowBalance(ALICE, address(lt)).amount, 100e18, "same-chain debt untouched");
        assertEq(ls.getBorrowBalance(ALICE, address(lt)).borrowIndex, 1e18, "same-chain index untouched");
        assertEq(lt.totalBorrows(), 100e18, "market repaid by 30e18");
        assertEq(token.balanceOf(address(lt)), 130e18, "30e18 pulled into the market");
    }

    /// Same-chain repayments still update the same-chain record: a partial repay lowers
    /// it, a max repay clears it.
    function test_patched_sameChainRepayStillUpdatesBalance() public {
        Exploit e = new Exploit();
        LendStorage ls = e.lendStorage();
        LToken lt = e.lToken();
        MiniToken token = e.token();
        CoreRouter router = e.coreRouter();

        token.mint(address(this), 100e18);
        token.approve(address(router), type(uint256).max);

        router.repayBorrow(ALICE, address(this), 40e18, address(lt), true);
        assertEq(ls.getBorrowBalance(ALICE, address(lt)).amount, 60e18, "partial same-chain repay");
        assertEq(lt.totalBorrows(), 90e18, "market repaid by 40e18");

        router.repayBorrow(ALICE, address(this), type(uint256).max, address(lt), true);
        assertEq(ls.getBorrowBalance(ALICE, address(lt)).amount, 0, "max repay clears the same-chain debt");
        assertEq(ls.getBorrowBalance(ALICE, address(lt)).borrowIndex, 0, "record deleted");
        assertEq(lt.totalBorrows(), 30e18, "only the cross-chain borrow remains");
        assertEq(token.balanceOf(address(this)), 0, "repayer paid exactly 100e18");
    }
}
