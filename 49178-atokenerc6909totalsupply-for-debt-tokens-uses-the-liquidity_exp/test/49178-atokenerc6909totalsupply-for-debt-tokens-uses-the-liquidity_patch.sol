// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ATokenERC6909.totalSupply
// rayMuls debt ids by getReserveNormalizedVariableDebt and aToken ids by
// getReserveNormalizedIncome, as Cod3x did in commit f8cd1275. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/49178-atokenerc6909totalsupply-for-debt-tokens-uses-the-liquidity.sol";

/// Lets the functionality test seat an aToken id next to the debt id.
contract ATokenERC6909Harness is ATokenERC6909 {
    constructor(Pool pool) ATokenERC6909(pool) {}

    function seat(uint256 id, uint256 scaled) external {
        scaledOf[id] = scaled;
        _underlyingAssetAddresses[id] = address(1);
    }
}

// Patch verification for finding 49178 (ATokenERC6909.totalSupply scales debt by the
// liquidity index). The control (the under-reported debt lets the withdraw through on
// the original code) is the PoC's own test,
// test/49178-atokenerc6909totalsupply-for-debt-tokens-uses-the-liquidity_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49178PatchTest is Test {
    /// Same run, patched aToken: totalSupply(1) reports the real 200e18 of debt, so the
    /// run's check that it read the short 100e18 fails and no collateral leaves the market.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Collateral token = e.token();
        ATokenERC6909 aToken = e.aToken();
        Market market = e.market();

        vm.expectRevert(bytes("reported 100e18"));
        e.run();

        // The run was rolled back: nothing paid, nothing transferred.
        assertEq(market.paid(), 0, "nothing paid");
        assertEq(market.collateral(), 150 ether, "collateral accounting");
        assertEq(token.balanceOf(address(e)), 0, "borrower received nothing");

        // The debt figure now matches the borrow-index debt.
        assertEq(aToken.totalSupply(1), 200 ether, "reported = real debt");
        assertEq(aToken.totalSupply(1), aToken.realDebt(1), "same index");

        // The same withdraw the exploit makes, on the state it builds, is now refused.
        token.mint(address(market), 150 ether);
        vm.expectRevert(bytes("hf"));
        market.withdraw(50 ether);
        assertEq(market.paid(), 0, "still nothing paid");
        assertEq(token.balanceOf(address(market)), 150 ether, "market keeps 150e18");
        console2.log("patched totalSupply(1)");
        console2.log(aToken.totalSupply(1));
    }

    /// The patched totalSupply still uses the liquidity index for aToken ids and the
    /// borrow index for the debt id; zero supply returns 0.
    function test_patched_totalSupplyPicksIndexById() public {
        Pool pool = new Pool();
        ATokenERC6909Harness aToken = new ATokenERC6909Harness(pool);
        uint256 aTokenId = 2;
        aToken.seat(aTokenId, 100 ether);

        assertTrue(aToken.isDebtToken(1), "id 1 is debt");
        assertFalse(aToken.isDebtToken(aTokenId), "id 2 is an aToken");
        assertEq(aToken.totalSupply(aTokenId), 100 ether, "aToken: 100e18 * income 1e27");
        assertEq(aToken.totalSupply(1), 200 ether, "debt: 100e18 * borrow 2e27");
        assertEq(aToken.totalSupply(3), 0, "empty id");
    }

    /// An honest withdraw that keeps collateral above the real debt still goes through.
    function test_patched_safeWithdrawStillPays() public {
        Exploit e = new Exploit();
        Collateral token = e.token();
        Market market = e.market();

        token.mint(address(market), 150 ether);
        // Raise the market's collateral record to 250e18 (slot 2 of Market) to model a
        // well-collateralised position: 250e18 - 50e18 >= 200e18 of real debt.
        vm.store(address(market), bytes32(uint256(2)), bytes32(uint256(250 ether)));
        assertEq(market.collateral(), 250 ether, "collateral seat");

        vm.prank(address(0xBEEF));
        market.withdraw(50 ether);
        assertEq(market.reported(), 200 ether, "withdraw checks the real debt");
        assertEq(market.paid(), 50 ether, "paid 50e18");
        assertEq(token.balanceOf(address(0xBEEF)), 50 ether, "user received 50e18");
        assertEq(market.collateral(), 200 ether, "collateral left equals the debt");
    }
}
