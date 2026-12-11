// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LendStorage gains
// borrowWithInterestDest(), which sums the cross-chain borrows whose DESTINATION is
// this chain, and getMaxLiquidationRepayAmount uses it instead of borrowWithInterest()
// for cross-chain liquidations, as the Sherlock issue's mitigation asks. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58377-lend-cross-chain-liquidation-computes-maxliquidatable-incorrectly.sol";

// Patch verification for LEND (Sherlock 2025-05) H-8, finding 58377.
// The control (the cap is 0 and the valid liquidation is blocked on the original code) is
// the PoC's own test, test/58377-lend-cross-chain-liquidation-computes-maxliquidatable-incorrectly_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58377PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant BORROWER = address(0xB0110);
    uint256 internal constant THIS_EID = 2;
    uint256 internal constant SRC_EID = 1;

    /// Same run, patched LendStorage: the $1000 inbound cross-chain debt is counted, the cap
    /// is 500e18, the $500 liquidation passes the router's check, and the run's assertion
    /// that the cap was miscalculated to 0 fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MarkerToken marker = e.marker();

        vm.expectRevert(bytes("cap not miscalculated to zero"));
        e.run();

        // Rolled back: no blocked-liquidation marker at the sink.
        assertEq(marker.balanceOf(SINK), 0, "no harm marked");
        assertEq(e.maxRepay(), 0, "run state rolled back");
        assertFalse(e.liquidationBlocked(), "run state rolled back");

        // On the same state the exploit builds, the cap is 50% of the real 1000e18 debt and
        // the valid 500e18 liquidation passes the router's check.
        LendStorage ls = e.vuln();
        address lToken = address(e.lToken());
        CrossChainRouter router = e.router();
        uint256 cap = ls.getMaxLiquidationRepayAmount(BORROWER, lToken, false);
        assertEq(cap, 500 ether, "cap = 50% of the 1000e18 inbound debt");
        assertEq(ls.borrowWithInterestDest(BORROWER, lToken), 1000 ether, "inbound debt counted");
        router.validateLiquidation(BORROWER, lToken, 500 ether);

        // A repay above the close-factor cap is still rejected.
        vm.expectRevert(bytes("Exceeds max liquidation"));
        router.validateLiquidation(BORROWER, lToken, 500 ether + 1);

        emit log_named_uint("patched maxLiquidationAmount", cap);
    }

    /// The patched cap counts inbound cross-chain debt with interest, ignores records whose
    /// destination is another chain, and leaves the same-chain path unchanged.
    function test_patched_crossChainCapCountsDestChainDebt() public {
        LToken lToken = new LToken();
        Lendtroller lendtroller = new Lendtroller();
        LendStorage ls = new LendStorage(address(lendtroller), THIS_EID);
        CrossChainRouter router = new CrossChainRouter(ls);
        address token = address(0xBEEF);
        ls.setUnderlying(address(lToken), token);

        // No debt: cap 0, a 1 wei liquidation is rejected.
        assertEq(ls.getMaxLiquidationRepayAmount(BORROWER, address(lToken), false), 0, "no debt, no cap");
        vm.expectRevert(bytes("Exceeds max liquidation"));
        router.validateLiquidation(BORROWER, address(lToken), 1);

        // Inbound 1000e18 borrowed at index 1e18; the market index is now 1.1e18 -> 1100e18 owed.
        ls.addCrossChainCollateral(
            BORROWER,
            token,
            LendStorage.Borrow({
                srcEid: SRC_EID,
                destEid: THIS_EID,
                principle: 1000 ether,
                borrowIndex: 1e18,
                borrowedlToken: address(lToken),
                srcToken: token
            })
        );
        // A record whose destination is a third chain is not owed here and is not counted.
        ls.addCrossChainCollateral(
            BORROWER,
            token,
            LendStorage.Borrow({
                srcEid: SRC_EID,
                destEid: 3,
                principle: 7000 ether,
                borrowIndex: 1e18,
                borrowedlToken: address(lToken),
                srcToken: token
            })
        );
        vm.store(address(lToken), bytes32(uint256(0)), bytes32(uint256(1.1e18)));
        assertEq(lToken.borrowIndex(), 1.1e18, "index set");

        assertEq(ls.borrowWithInterestDest(BORROWER, address(lToken)), 1100 ether, "inbound debt with interest");
        assertEq(ls.borrowWithInterest(BORROWER, address(lToken)), 0, "old helper unchanged (local-origin only)");
        assertEq(ls.getMaxLiquidationRepayAmount(BORROWER, address(lToken), false), 550 ether, "50% of 1100e18");
        router.validateLiquidation(BORROWER, address(lToken), 550 ether);
        vm.expectRevert(bytes("Exceeds max liquidation"));
        router.validateLiquidation(BORROWER, address(lToken), 550 ether + 1);

        // Same-chain path is untouched.
        assertEq(ls.getMaxLiquidationRepayAmount(BORROWER, address(lToken), true), 0, "same-chain path unchanged");
    }
}
