// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the cross-chain arm of
// LendStorage.getMaxLiquidationRepayAmount sums the borrows whose destination is this
// chain (new borrowWithInterestDestination) instead of borrowWithInterest, as the
// Sherlock issue's mitigation asks. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/58377-h-8-cross-chain-liquidations-will-be-blocked-due-to-incorrec.sol";

// Patch verification for finding 58377 (cross-chain liquidation cap ignores
// destination-chain debt). The control (the cap is 0 and the repay is rejected on the
// original code) is the PoC's own test,
// test/58377-h-8-cross-chain-liquidations-will-be-blocked-due-to-incorrec_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58377PatchTest is Test {
    address internal constant BORROWER = address(0xB0110);
    address internal constant TOKEN = address(0xDEAD);

    /// Same run, patched LendStorage: the cap is 500, the 500 repay passes the router,
    /// so the exploit's check that the cap is 0 fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("cap not zero"));
        e.run();

        // The run was rolled back; nothing recorded a blocked liquidation.
        assertFalse(e.liquidationBlocked(), "no blocked liquidation recorded");
        assertEq(e.maxRepay(), 0, "run state rolled back");

        // The same state the exploit builds now gives the fair cap and passes the router.
        LendStorage s = e.vuln();
        s.addCrossChainCollateral(BORROWER, TOKEN, _borrow(1, 2, 1000 ether, address(e.lToken())));
        uint256 cap = s.getMaxLiquidationRepayAmount(BORROWER, address(e.lToken()), false);
        assertEq(cap, 500 ether, "cap is half of the 1000 destination debt");
        e.router().validateLiquidation(BORROWER, address(e.lToken()), 500 ether);
        console2.log("patched cross-chain cap");
        console2.log(cap);
    }

    /// The patched cap still enforces the close factor, counts only rows whose destination
    /// is this chain, and leaves the same-chain arm as it was.
    function test_patched_capCountsDestinationDebtOnly() public {
        LToken lToken = new LToken();
        Lendtroller lendtroller = new Lendtroller();
        LendStorage s = new LendStorage(address(lendtroller), 2);
        CrossChainRouter router = new CrossChainRouter(s);
        s.setUnderlying(address(lToken), TOKEN);

        // No debt: cap 0, any repay rejected.
        assertEq(s.getMaxLiquidationRepayAmount(BORROWER, address(lToken), false), 0, "empty");
        vm.expectRevert(bytes("Exceeds max liquidation"));
        router.validateLiquidation(BORROWER, address(lToken), 1);

        // Inbound 1000 from chain 1 plus 400 from chain 3, both destined here: cap 700.
        s.addCrossChainCollateral(BORROWER, TOKEN, _borrow(1, 2, 1000 ether, address(lToken)));
        s.addCrossChainCollateral(BORROWER, TOKEN, _borrow(3, 2, 400 ether, address(lToken)));
        // A row destined to another chain is not debt on this chain.
        s.addCrossChainCollateral(BORROWER, TOKEN, _borrow(2, 5, 900 ether, address(lToken)));
        assertEq(s.getMaxLiquidationRepayAmount(BORROWER, address(lToken), false), 700 ether, "cap 700");
        assertEq(s.borrowWithInterestDestination(BORROWER, address(lToken)), 1400 ether, "destination debt");

        // The close factor is still enforced: 700 passes, 700 + 1 wei does not.
        router.validateLiquidation(BORROWER, address(lToken), 700 ether);
        vm.expectRevert(bytes("Exceeds max liquidation"));
        router.validateLiquidation(BORROWER, address(lToken), 700 ether + 1);

        // borrowWithInterest itself is unchanged (still 0 for these rows), and the
        // same-chain arm still uses borrowWithInterestSame.
        assertEq(s.borrowWithInterest(BORROWER, address(lToken)), 0, "borrowWithInterest unchanged");
        assertEq(s.getMaxLiquidationRepayAmount(BORROWER, address(lToken), true), 0, "same-chain arm unchanged");
    }

    function _borrow(uint256 src, uint256 dest, uint256 principle, address lToken)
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
            srcToken: TOKEN
        });
    }
}
