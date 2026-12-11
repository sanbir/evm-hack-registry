// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CrossChainRouter.borrowCrossChain
// checks the borrow against the free collateral and locks it in LendStorage before it
// dispatches the request, as the Sherlock finding's mitigation asks. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/58389-h-20-multiple-cross-chain-borrows-using-same-collateral-sh.sol";

// Patch verification for finding 58389 (LEND H-20: cross-chain borrows reuse collateral).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58389-h-20-multiple-cross-chain-borrows-using-same-collateral-sh_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58389PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant COLLATERAL = 1_000e18;

    /// Same attack, patched router: the second borrow against the same collateral reverts,
    /// so the whole run (and with it the first borrow) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();

        vm.expectRevert(bytes("insufficient collateral"));
        exp.run();

        // run() reverted as a whole: nothing it deployed or borrowed survives.
        assertEq(address(exp.token()), address(0), "run rolled back");
        assertEq(address(exp.router()), address(0), "router deployment rolled back");

        // The same sequence step by step, to show where it stops and what the
        // destination markets keep.
        Token token = new Token();
        LendStorage store = new LendStorage();
        DestMarket destB = new DestMarket(token);
        DestMarket destC = new DestMarket(token);
        CrossChainRouter router = new CrossChainRouter(store);
        store.setCollateral(address(this), COLLATERAL);
        token.mint(address(destB), COLLATERAL);
        token.mint(address(destC), COLLATERAL);

        router.borrowCrossChain(COLLATERAL, destB); // first borrow: 1,000, locked at source
        assertEq(store.locked(address(this)), COLLATERAL, "collateral reserved");
        assertEq(store.availableCollateral(address(this)), 0, "nothing left to reuse");

        vm.expectRevert(bytes("insufficient collateral"));
        router.borrowCrossChain(COLLATERAL, destC); // same collateral, second chain

        emit log_named_uint("collateral posted   ", COLLATERAL);
        emit log_named_uint("total borrowed      ", token.balanceOf(address(this)));
        emit log_named_uint("destC reserve kept  ", token.balanceOf(address(destC)));
        assertEq(token.balanceOf(address(this)), COLLATERAL, "borrow capped at collateral");
        assertEq(token.balanceOf(address(destC)), COLLATERAL, "second market not drained");
        assertEq(token.balanceOf(SINK), 0, "no unbacked debt");
    }

    /// Honest use still works: a borrower can split the collateral across destinations,
    /// each borrow reserves only its own amount, and the total is capped at the collateral.
    function test_patched_splitBorrowsUpToCollateral() public {
        Token token = new Token();
        LendStorage store = new LendStorage();
        DestMarket destB = new DestMarket(token);
        DestMarket destC = new DestMarket(token);
        CrossChainRouter router = new CrossChainRouter(store);
        store.setCollateral(address(this), COLLATERAL);
        token.mint(address(destB), COLLATERAL);
        token.mint(address(destC), COLLATERAL);

        router.borrowCrossChain(600e18, destB);
        assertEq(store.availableCollateral(address(this)), 400e18, "600 reserved");
        router.borrowCrossChain(400e18, destC);
        assertEq(store.availableCollateral(address(this)), 0, "all reserved");
        assertEq(token.balanceOf(address(this)), COLLATERAL, "1,000 borrowed in total");
        assertEq(token.balanceOf(address(destB)), 400e18, "destB lent 600");
        assertEq(token.balanceOf(address(destC)), 600e18, "destC lent 400");

        // One more unit is over the collateral and is refused at the source.
        vm.expectRevert(bytes("insufficient collateral"));
        router.borrowCrossChain(1, destB);
    }
}
