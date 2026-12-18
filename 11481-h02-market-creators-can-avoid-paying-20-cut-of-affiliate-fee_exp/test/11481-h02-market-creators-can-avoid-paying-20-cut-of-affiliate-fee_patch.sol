// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Market.recordMarketCreatorFees no
// longer compares the trade's fingerprint with the affiliate's stored fingerprint, OpenZeppelin's
// main recommendation for H02 ("consider removing the fingerprint mechanism entirely").
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/11481-h02-market-creators-can-avoid-paying-20-cut-of-affiliate-fee.sol";

// Patch verification for finding 11481 (market creator skips the trader's 20% affiliate source cut).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/11481-h02-market-creators-can-avoid-paying-20-cut-of-affiliate-fee_exp.sol.
//
// Run: cd 11481-h02-market-creators-can-avoid-paying-20-cut-of-affiliate-fee_exp && forge test --offline -vv
contract Finding11481PatchTest is Test {
    uint256 constant FEE = 5000 ether;
    uint256 constant N = 200 ether;
    bytes32 constant SRC = bytes32(uint256(1));
    bytes32 constant REF = bytes32(uint256(2));

    Cash cash;
    Affiliates affiliates;
    Creator creator;
    Trader trader;
    Market controlMarket;
    Market attackMarket;

    /// Same deployment as Exploit's constructor, but this test is the markets' fee sender,
    /// so the attack steps can be replayed one by one and the victim's balances checked.
    function _deploy() internal {
        cash = new Cash();
        affiliates = new Affiliates();
        creator = new Creator();
        trader = new Trader();
        controlMarket = new Market(address(cash), address(affiliates), address(creator));
        attackMarket = new Market(address(cash), address(affiliates), address(creator));
        cash.mint(address(controlMarket), FEE);
        cash.mint(address(attackMarket), FEE);
    }

    /// Same attack, patched Market: the overwritten fingerprint no longer matters, the second trade
    /// pays the trader the 200 CASH cut, and the Exploit's own "skippedCut == 0" check reverts.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        vm.expectRevert(bytes("attack paid the cut"));
        exploit.run();
        assertEq(exploit.cash().balanceOf(address(exploit.creator())), 0, "creator kept nothing");
        assertEq(exploit.cash().balanceOf(address(exploit.attackMarket())), FEE, "attack market untouched");

        // The same steps without the Exploit's final asserts: the harm itself does not happen.
        _deploy();
        creator.setFp(address(affiliates), REF);
        trader.bind(address(affiliates), address(creator), SRC);
        controlMarket.recordMarketCreatorFees(FEE, address(trader), SRC);
        assertEq(cash.balanceOf(address(trader)), N, "control cut");

        creator.setFp(address(affiliates), SRC); // the front-run still succeeds ...
        attackMarket.recordMarketCreatorFees(FEE, address(trader), SRC); // ... but changes nothing

        uint256 secondCut = cash.balanceOf(address(trader)) - N;
        assertEq(secondCut, N, "second trade pays the 200 CASH cut");
        assertEq(cash.balanceOf(address(creator)), 0, "creator keeps no cut");
        assertEq(attackMarket.affiliateFeesAttoCash(address(creator)), FEE / 5 - N, "referrer accrues 800");
        assertEq(attackMarket.marketCreatorFeesAttoCash(), FEE - FEE / 5, "creator fees net of affiliate fee");
        console2.log("second trade source cut", secondCut);
        console2.log("creator balance", cash.balanceOf(address(creator)));
    }

    /// The fix removes the cause, not just rotation: a creator who never set a fingerprint and
    /// writes the trader's value for the first time (the case "revert on a second setFingerprint"
    /// would not cover) still cannot skip the cut.
    function test_patched_firstWriteFrontRunStillPays() public {
        _deploy();
        trader.bind(address(affiliates), address(creator), SRC);
        creator.setFp(address(affiliates), SRC); // first write, equal to the trader's fingerprint
        attackMarket.recordMarketCreatorFees(FEE, address(trader), SRC);
        assertEq(cash.balanceOf(address(trader)), N, "trader paid 200 CASH");
        assertEq(cash.balanceOf(address(creator)), 0, "creator keeps nothing");
        assertEq(attackMarket.affiliateFeesAttoCash(address(creator)), FEE / 5 - N, "referrer accrues 800");
    }

    /// Honest flows still work: a referred trade splits the affiliate fee 200/800, a trade with
    /// no referrer pays no affiliate, and self-referral is still refused by address.
    function test_patched_affiliateFlowsStillWork() public {
        _deploy();
        trader.bind(address(affiliates), address(creator), SRC);
        controlMarket.recordMarketCreatorFees(FEE, address(trader), REF);
        assertEq(cash.balanceOf(address(trader)), N, "source cut");
        assertEq(controlMarket.affiliateFeesAttoCash(address(creator)), 800 ether, "referrer share");
        assertEq(controlMarket.marketCreatorFeesAttoCash(), 4000 ether, "creator fees");

        address loner = address(0xBEEF);
        attackMarket.recordMarketCreatorFees(FEE, loner, SRC);
        assertEq(cash.balanceOf(loner), 0, "no referrer, no cut");
        // The reduction pays the creator the unowed 20% directly and accrues the rest: the full fee.
        assertEq(
            attackMarket.marketCreatorFeesAttoCash() + cash.balanceOf(address(creator)), FEE, "full fee to creator"
        );
        assertEq(attackMarket.affiliateFeesAttoCash(address(creator)), 0, "no affiliate accrual");

        vm.prank(loner);
        vm.expectRevert(bytes("self"));
        affiliates.setReferrer(loner);
        assertEq(affiliates.getAndValidateReferrer(loner, address(0)), address(0), "no self referral");
    }
}
