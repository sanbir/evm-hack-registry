// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CrossChainRouter's
// _handleBorrowCrossChainRequest calls lendStorage.distributeBorrowerLend BEFORE it adds
// payload.amount to the borrower's crossChainCollaterals entry, as the Sherlock finding
// recommends. Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the run it performs.
import "../patch/src/test/58384-lend-incorrect-distribution-of-lend-tokens-to-users.sol";

// Patch verification for finding 58384 (LEND distributed on the already-inflated
// cross-chain collateral balance). The control (the over-credit happens on the original
// code) is the PoC's own test,
// test/58384-lend-incorrect-distribution-of-lend-tokens-to-users_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58384PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant ATTACKER = address(0xA11CE);
    address internal constant REF_USER = address(0xB0B);
    uint256 internal constant EID = 1;

    function _payload(address sender, uint256 amount, LToken lToken, MiniToken underlying)
        internal
        pure
        returns (CrossChainRouter.LZPayload memory)
    {
        return CrossChainRouter.LZPayload({
            amount: amount,
            borrowIndex: 1e18,
            collateral: type(uint256).max,
            sender: sender,
            destlToken: address(lToken),
            liquidator: address(0),
            srcToken: address(underlying),
            contractType: 0
        });
    }

    function _principle(LendStorage ls, address user, MiniToken underlying) internal view returns (uint256) {
        LendStorage.Borrow[] memory c = ls.getCrossChainCollaterals(user, address(underlying));
        return c.length == 0 ? 0 : c[0].principle;
    }

    /// Same run, patched router: the attacker's borrow is rewarded on its 1000e18
    /// pre-borrow balance only, exactly like the correct-order reference, so the run's
    /// `require(attackerAccrued > referenceAccrued)` fails and nothing is over-credited.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LendStorage ls = e.lendStorage();
        MiniToken lend = e.lend();

        vm.expectRevert(bytes("no over-distribution"));
        e.run();

        // The run was rolled back: no surplus LEND at the sink, no accrual recorded.
        assertEq(lend.balanceOf(SINK), 0, "no surplus LEND materialized");
        assertEq(e.overCredit(), 0, "no over-credit recorded");
        assertEq(ls.lendAccrued(ATTACKER), 0, "attacker accrual rolled back");

        // Rebuild the run's exact state on the same contracts and replay the attacker's
        // borrow through the patched router, without the exploit's final check.
        MiniToken underlying = e.underlying();
        LToken lToken = e.lToken();
        CrossChainRouter router = e.router();
        vm.startPrank(address(e));
        e.coreRouter().setCrossChainRouter(address(router));
        ls.setLendtroller(address(e.lendtroller()));
        ls.setCurrentEid(EID);
        ls.setLTokenToUnderlying(address(lToken), address(underlying));
        e.lendtroller().setLendBorrowIndex(2e36);
        underlying.mint(address(e.coreRouter()), 10_000e18);
        ls.addCrossChainCollateral(
            ATTACKER,
            address(underlying),
            LendStorage.Borrow({
                srcEid: EID,
                destEid: EID,
                principle: 1000e18,
                borrowIndex: 1e18,
                borrowedlToken: address(lToken),
                srcToken: address(underlying)
            })
        );
        ls.setLendBorrowerIndex(address(lToken), ATTACKER, 1e36);
        vm.stopPrank();

        router.handleBorrowCrossChainRequest(_payload(ATTACKER, 1000e18, lToken, underlying), uint32(EID));

        // Reward = 1000e18 held principle * deltaIndex 1.0, not 2000e18.
        assertEq(ls.lendAccrued(ATTACKER), 1000e18, "LEND paid on the pre-borrow balance only");
        // The borrow itself still happened and was recorded.
        assertEq(_principle(ls, ATTACKER, underlying), 2000e18, "principle updated after distribution");
        assertEq(underlying.balanceOf(ATTACKER), 1000e18, "borrow disbursed");
        assertEq(ls.lendBorrowerIndex(address(lToken), ATTACKER), 2e36, "borrower index checkpointed");
        emit log_named_uint("patched attacker LEND accrued", ls.lendAccrued(ATTACKER));
    }

    /// Cross-chain borrows still work and LEND still accrues on balances that were
    /// actually held: a first borrow earns nothing for the past period, a later borrow
    /// earns the reward on the earlier principle over the period it was held.
    function test_patched_crossChainBorrowStillAccruesLend() public {
        MiniToken underlying = new MiniToken("USD Coin", "USDC");
        LToken lToken = new LToken();
        Lendtroller lendtroller = new Lendtroller();
        LendStorage ls = new LendStorage();
        CoreRouter core = new CoreRouter(underlying);
        CrossChainRouter router = new CrossChainRouter(ls, address(core), EID);
        core.setCrossChainRouter(address(router));
        ls.setLendtroller(address(lendtroller));
        ls.setCurrentEid(EID);
        ls.setLTokenToUnderlying(address(lToken), address(underlying));
        underlying.mint(address(core), 10_000e18);
        lendtroller.setLendBorrowIndex(2e36);

        // First borrow (new entry): no balance was held before, so no LEND for the past period.
        router.handleBorrowCrossChainRequest(_payload(REF_USER, 1000e18, lToken, underlying), uint32(EID));
        assertEq(ls.lendAccrued(REF_USER), 0, "first borrow earns no back-dated LEND");
        assertEq(_principle(ls, REF_USER, underlying), 1000e18, "new collateral entry added");
        assertEq(ls.lendBorrowerIndex(address(lToken), REF_USER), 2e36, "checkpointed at 2e36");
        assertEq(underlying.balanceOf(REF_USER), 1000e18, "first borrow disbursed");

        // One more LEND period passes (2e36 -> 3e36), then a second borrow of 500e18.
        lendtroller.setLendBorrowIndex(3e36);
        router.handleBorrowCrossChainRequest(_payload(REF_USER, 500e18, lToken, underlying), uint32(EID));
        assertEq(ls.lendAccrued(REF_USER), 1000e18, "1000e18 held for one period earns 1000e18 LEND");
        assertEq(_principle(ls, REF_USER, underlying), 1500e18, "existing entry updated");
        assertEq(underlying.balanceOf(REF_USER), 1500e18, "second borrow disbursed");
        assertEq(ls.lendBorrowerIndex(address(lToken), REF_USER), 3e36, "checkpointed at 3e36");
    }
}
