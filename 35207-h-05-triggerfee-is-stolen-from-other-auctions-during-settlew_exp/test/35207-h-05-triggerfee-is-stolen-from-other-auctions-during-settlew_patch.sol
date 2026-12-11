// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AuctionHouse.settleWithBuyout
// pays the triggerFee with safeTransferFrom(msg.sender, originator, fee), i.e. from the
// buyer, as Gondi's mitigation of H-05 does. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/35207-h-05-triggerfee-is-stolen-from-other-auctions-during-settlew.sol";

// Patch verification for finding 35207 (Gondi H-05, triggerFee paid from the contract
// balance in settleWithBuyout). The control (the fee is taken from the other auction's
// escrow on the original code) is the PoC's own test,
// test/35207-h-05-triggerfee-is-stolen-from-other-auctions-during-settlew_exp.sol.
//
// Run offline: forge test --offline -vv
contract TriggerFeePatchTest is Test {
    address internal constant ORIGINATOR_B = address(0x0B);
    address internal constant LENDER_B_OTHER = address(0xB2);

    /// Same run, patched house: the buyout now has to pull the 10e18 fee from the buyer.
    /// The exploit only approved the 100e18 repayment, so the pull reverts with `allow`
    /// and the whole run is rolled back. The originator gets nothing and no escrow moves.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        MockERC20 usdc = exp.usdc();
        AuctionHouse house = exp.house();

        vm.expectRevert(bytes("allow"));
        exp.run();

        // Nothing left the shared balance; the originator was not paid from anyone's escrow.
        assertEq(usdc.balanceOf(ORIGINATOR_B), 0, "originator got no fee");
        assertEq(house.contractBalance(address(usdc)), 0, "no escrow moved (run rolled back)");
        assertEq(usdc.balanceOf(address(exp)), 1200e18, "exploit funds untouched");
        assertEq(house.nextAuctionId(), 1, "no auction left open");
        console2.log("originator B balance after patched run", usdc.balanceOf(ORIGINATOR_B));
    }

    /// The same two-auction state with an honest buyer who approves repayment + fee:
    /// the buyout settles, the originator is paid 10e18 by the buyer, and both
    /// auctions' escrow (1000e18 + 100e18) stays in the house.
    function test_patched_buyoutChargesBuyerAndKeepsEscrow() public {
        (MockERC20 usdc, AuctionHouse house) = _deploy();
        _open(house, usdc, address(0x0A), address(0xA1), 1000e18);
        uint256 idB = _open(house, usdc, ORIGINATOR_B, LENDER_B_OTHER, 100e18);
        assertEq(house.contractBalance(address(usdc)), 1100e18, "A + B escrowed");

        // The main lender buys B out: 100e18 to the other lender + 10% fee = 110e18.
        address buyer = address(0xB0B);
        usdc.mint(buyer, 110e18);
        vm.startPrank(buyer);
        usdc.approve(address(house), 110e18);
        house.settleWithBuyout(idB);
        vm.stopPrank();

        assertEq(usdc.balanceOf(LENDER_B_OTHER), 100e18, "other lender repaid");
        assertEq(usdc.balanceOf(ORIGINATOR_B), 10e18, "originator paid the trigger fee");
        assertEq(usdc.balanceOf(buyer), 0, "buyer paid repayment + fee");
        assertEq(house.contractBalance(address(usdc)), 1100e18, "no auction's escrow was used");
        (,,,,,, bool settled) = house.auctions(idB);
        assertTrue(settled, "B settled");
    }

    /// A buyer who funds only the repayment, not the fee, cannot settle, and the
    /// escrow in the house is untouched.
    function test_patched_buyoutWithoutFeeReverts() public {
        (MockERC20 usdc, AuctionHouse house) = _deploy();
        _open(house, usdc, address(0x0A), address(0xA1), 1000e18);
        uint256 idC = _open(house, usdc, address(0x0C), address(0xC2), 50e18);

        address cheap = address(0xCAFE);
        usdc.mint(cheap, 50e18);
        vm.startPrank(cheap);
        usdc.approve(address(house), 50e18);
        vm.expectRevert(bytes("allow"));
        house.settleWithBuyout(idC);
        vm.stopPrank();

        assertEq(house.contractBalance(address(usdc)), 1050e18, "escrow intact after failed buyout");
        assertEq(usdc.balanceOf(address(0x0C)), 0, "no fee paid");
    }

    function _deploy() internal returns (MockERC20 usdc, AuctionHouse house) {
        usdc = new MockERC20();
        house = new AuctionHouse(new MultiSourceLoanStub());
        usdc.approve(address(house), type(uint256).max);
    }

    /// Opens a one-tranche auction with a 10% trigger fee; this contract escrows `owed`.
    function _open(AuctionHouse house, MockERC20 usdc, address originator, address lender, uint256 owed)
        internal
        returns (uint256)
    {
        usdc.mint(address(this), owed);
        address[] memory l = new address[](1);
        uint256[] memory o = new uint256[](1);
        l[0] = lender;
        o[0] = owed;
        return house.openAuction(address(usdc), originator, 1000, l, o);
    }
}
