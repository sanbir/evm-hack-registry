// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FraxlendPair.leveragedPosition
// calls updateExchangeRate() before it books debt, as Fraxlend's published
// FraxlendPairCore does. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/17912-leveragedposition-and-repayassetwithcollateral-do-not-update.sol";

// Patch verification for finding 17912 (leveragedPosition does not update exchangeRate).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/17912-leveragedposition-and-repayassetwithcollateral-do-not-update_exp.sol.
//
// Run offline: forge test --offline -vv
contract LeveragedPositionPatchTest is Test {
    /// Same attack, patched pair: Alice's leveragedPosition refreshes the rate to 2e18,
    /// so Bob's 1000 FRAX mints 500 shares, not 1000. The Exploit's own check that it
    /// got the stale 1000 shares fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AssetToken asset = e.asset();
        FraxlendPair pair = e.pair();
        assertEq(asset.balanceOf(address(e)), 1000 ether, "setup: bob holds 1000 FRAX");

        vm.expectRevert(bytes("stale mint"));
        e.run();

        // Nothing moved: Bob keeps exactly his 1000 FRAX, the pair keeps Alice's deposit.
        assertEq(asset.balanceOf(address(e)), 1000 ether, "bob gained nothing");
        assertEq(pair.totalAssets(), 1000 ether, "pair assets intact");
        assertEq(pair.totalShares(), 1000 ether, "no shares minted to bob");
        assertEq(pair.sharesOf(address(e)), 0, "bob holds no shares");
        assertEq(pair.sharesOf(address(e.alice())), 1000 ether, "alice shares");
    }

    /// The same sequence driven step by step (no exploit-side checks): with the fix,
    /// leveragedPosition writes the fresh 2e18 rate, Bob's deposit mints the fair 500
    /// shares and withdraws exactly the 1000 FRAX he put in. Alice keeps the interest.
    function test_patched_leveragedPositionRefreshesRate() public {
        AssetToken asset = new AssetToken();
        FraxlendPair pair = new FraxlendPair(asset);
        Borrower alice = new Borrower();
        asset.mint(address(alice), 1000 ether);
        asset.mint(address(this), 1000 ether);
        alice.seed(pair, asset, 1000 ether);

        pair.accrueInterest(1000 ether);
        assertEq(pair.exchangeRate(), 1 ether, "rate still stale before the borrow");

        alice.lever(pair, 100 ether);
        assertEq(pair.exchangeRate(), 2 ether, "leveragedPosition refreshed the rate");
        assertEq(pair.debt(address(alice)), 100 ether, "debt booked");

        asset.approve(address(pair), 1000 ether);
        uint256 shares = pair.mint(1000 ether);
        assertEq(shares, 500 ether, "fair mint");
        uint256 out = pair.withdraw(shares);
        assertEq(out, 1000 ether, "fair withdraw");
        assertEq(asset.balanceOf(address(this)), 1000 ether, "bob: no profit, no loss");
        assertEq(pair.totalAssets(), 2000 ether, "alice keeps the interest");

        console2.log("patched shares for 1000 FRAX");
        console2.log(shares);
        console2.log("patched withdraw");
        console2.log(out);
    }

    /// Solvency is now checked against the fresh rate: after interest, Alice's 1000
    /// shares are worth 2000 FRAX, so a 1500 FRAX position is allowed (the stale 1e18
    /// rate would have priced her collateral at 1000), and 2100 is rejected.
    function test_patched_solvencyUsesFreshRate() public {
        AssetToken asset = new AssetToken();
        FraxlendPair pair = new FraxlendPair(asset);
        Borrower alice = new Borrower();
        asset.mint(address(alice), 1000 ether);
        alice.seed(pair, asset, 1000 ether);
        pair.accrueInterest(1000 ether);

        vm.expectRevert(bytes("FraxLendPair: user is insolvent"));
        alice.lever(pair, 2100 ether);

        alice.lever(pair, 1500 ether);
        assertEq(pair.debt(address(alice)), 1500 ether, "position within fresh collateral");
        assertEq(pair.exchangeRate(), 2 ether, "fresh rate");
    }
}
