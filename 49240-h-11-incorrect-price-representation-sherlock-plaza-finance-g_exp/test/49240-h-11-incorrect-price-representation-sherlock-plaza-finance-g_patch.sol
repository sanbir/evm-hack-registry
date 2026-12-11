// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BondOracleAdapter.latestRoundData()
// converts the Q64.96 priceX96 to an 18-decimal price (the report's conversion) before returning
// it. Everything else is byte-for-byte the vulnerable file, including the Exploit and its run().
import "../patch/src/test/49240-h-11-incorrect-price-representation-sherlock-plaza-finance-g.sol";

// Patch verification for finding 49240 (Plaza Finance H-11, Sherlock issue 1016).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/49240-h-11-incorrect-price-representation-sherlock-plaza-finance-g_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49240PatchTest is Test {
    uint256 constant PRICE_X96 = 24408239790603697707980053009065971527; // report step 2
    uint256 constant PRICE_18 = 3245959692053023671448; // report step 3, ~3245.96 USDC per WETH
    uint256 constant MISSCALED_PAYOUT = 24408239790603697707; // PRICE_X96 / 1e18, what 1 wei borrowed before

    /// Same attack, patched adapter: the answer is no longer the raw priceX96, so run()'s
    /// check for the mis-scaled answer reverts before the vault is funded or borrowed from.
    /// Then the attack's borrow is replayed with the vault holding the full mis-scaled payout:
    /// 1 wei of collateral gets only its fair 3245 wei.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 quote = e.quote();
        Vault vault = e.vault();

        vm.expectRevert(bytes("priceX96"));
        e.run();
        assertEq(quote.balanceOf(address(e)), 0, "exploit borrowed nothing");

        // The borrow step on its own, against a vault funded with the 24.408 tokens the attack drained.
        quote.mint(address(vault), MISSCALED_PAYOUT);
        address borrower = makeAddr("borrower");
        vm.prank(borrower);
        uint256 got = vault.borrow(1);
        emit log_named_uint("1 wei of collateral borrows (wei)", got);
        assertEq(got, 3245, "1 wei of collateral is worth 3245 wei");
        assertEq(quote.balanceOf(borrower), 3245, "borrower holds dust");
        assertEq(quote.balanceOf(address(vault)), MISSCALED_PAYOUT - 3245, "vault keeps the rest");
    }

    /// The adapter still answers, now in 18 decimals, and an honest 1 WETH borrow gets the fair
    /// ~3245.96 quote tokens.
    function test_patched_answerIs18DecimalsAndBorrowIsFair() public {
        Exploit e = new Exploit();
        BondOracleAdapter oracle = e.oracle();
        MockERC20 quote = e.quote();
        Vault vault = e.vault();

        (, int256 answer,, uint256 updatedAt,) = oracle.latestRoundData();
        emit log_named_uint("answer", uint256(answer));
        assertEq(uint256(answer), PRICE_18, "18-decimal price");
        assertEq(updatedAt, block.timestamp, "fresh");
        uint256 priceX96 = oracle.getPriceX96FromSqrtPriceX96(oracle.getSqrtRatioAtTick(200_000));
        assertEq(priceX96, PRICE_X96, "same observation");
        assertEq(oracle.fairPrice18(priceX96), uint256(answer), "answer is the report's conversion");

        quote.mint(address(vault), 5000 ether);
        address borrower = makeAddr("borrower");
        vm.prank(borrower);
        uint256 got = vault.borrow(1 ether);
        assertEq(got, PRICE_18, "1 WETH borrows ~3245.96 quote tokens");
        assertEq(quote.balanceOf(borrower), PRICE_18, "borrower paid");
        assertEq(quote.balanceOf(address(vault)), 5000 ether - PRICE_18, "vault keeps the remainder");
    }
}
