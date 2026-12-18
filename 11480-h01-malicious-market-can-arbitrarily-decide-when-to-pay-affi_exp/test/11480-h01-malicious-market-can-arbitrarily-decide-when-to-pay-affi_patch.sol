// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Affiliates keeps a registry of
// validators deployed from the known template (createAffiliateValidator), and
// Market.setAffiliateValidator only accepts address(0) or a registered validator, the fix
// Augur shipped in commit 8e62ffe8. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/11480-h01-malicious-market-can-arbitrarily-decide-when-to-pay-affi.sol";

// Patch verification for finding 11480 (a market-chosen affiliate validator can skip the
// affiliate payment). The control (the attack succeeds on the original code) is the PoC's own
// test, test/11480-h01-malicious-market-can-arbitrarily-decide-when-to-pay-affi_exp.sol.
//
// Run offline: cd 11480-h01-malicious-market-can-arbitrarily-decide-when-to-pay-affi_exp && forge test --offline -vv
contract Finding11480PatchTest is Test {
    uint256 constant FEE = 5000 ether;
    uint256 constant N = 1000 ether;
    bytes32 constant SRC = bytes32(uint256(1));
    bytes32 constant REF = bytes32(uint256(2));

    /// Same attack, patched code: the market refuses the reverting validator, so run() reverts
    /// before any fee is recorded and the creator skims nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Cash cash = e.cash();

        vm.expectRevert(bytes("unknown affiliate validator"));
        e.run();

        // Nothing was skimmed and the attack market still holds the whole 5,000 CASH fee.
        assertEq(cash.balanceOf(address(e.creator())), 0, "creator skimmed nothing");
        assertEq(cash.balanceOf(address(e.attackMarket())), FEE, "attack market keeps the fee");
        assertEq(e.attackMarket().affiliateValidator(), address(0), "malicious validator not installed");
        assertEq(e.attackMarket().marketCreatorFeesAttoCash(), 0, "no fee recorded");
        assertFalse(e.affiliates().affiliateValidators(address(e.malicious())), "malicious not registered");
        console2.log("creator skim after patched attack");
        console2.log(cash.balanceOf(address(e.creator())));
    }

    /// A market creator can still use a validator, but only one deployed from the known
    /// template; the same trade then pays the full affiliate fee (200 source + 800 referrer).
    function test_patched_templateValidatorPaysAffiliates() public {
        (Cash cash, Affiliates affiliates, Market market, Creator creator, Trader trader, Referrer referrer) = _world();

        HonestValidator validator = affiliates.createAffiliateValidator();
        assertTrue(affiliates.affiliateValidators(address(validator)), "template validator registered");
        market.setAffiliateValidator(address(validator));
        assertEq(market.affiliateValidator(), address(validator), "validator installed");

        market.recordMarketCreatorFees(FEE, address(trader), SRC);

        assertEq(cash.balanceOf(address(trader)), N / 5, "source cut 200 CASH");
        assertEq(cash.balanceOf(address(referrer)), N - N / 5, "referrer 800 CASH");
        assertEq(market.affiliateFeesAttoCash(address(referrer)), N - N / 5, "referrer accrual");
        assertEq(market.marketCreatorFeesAttoCash(), FEE - N, "creator keeps the fair 4,000 CASH");
        assertEq(cash.balanceOf(address(creator)), 0, "no skim");
        console2.log("template validator: source cut, referrer fee");
        console2.log(cash.balanceOf(address(trader)));
        console2.log(cash.balanceOf(address(referrer)));
    }

    /// A market with no validator (address(0)) is still allowed and pays affiliates; an
    /// arbitrary validator deployed outside the registry is refused.
    function test_patched_noValidatorAllowed_arbitraryRefused() public {
        (Cash cash,, Market market,, Trader trader, Referrer referrer) = _world();

        HonestValidator outside = new HonestValidator();
        vm.expectRevert(bytes("unknown affiliate validator"));
        market.setAffiliateValidator(address(outside));

        market.setAffiliateValidator(address(0));
        market.recordMarketCreatorFees(FEE, address(trader), SRC);
        assertEq(cash.balanceOf(address(trader)) + cash.balanceOf(address(referrer)), N, "affiliate fee paid in full");
    }

    function _world()
        internal
        returns (Cash cash, Affiliates affiliates, Market market, Creator creator, Trader trader, Referrer referrer)
    {
        cash = new Cash();
        affiliates = new Affiliates();
        creator = new Creator();
        trader = new Trader();
        referrer = new Referrer();
        market = new Market(address(cash), address(affiliates), address(creator)); // this test is the fee sender
        cash.mint(address(market), FEE);
        referrer.setFp(address(affiliates), REF);
        trader.bind(address(affiliates), address(referrer), SRC);
    }
}
