// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the long-term cancel only
// matches rentals whose rentalType is true (long-term), as the finding recommends and the
// sponsor confirmed ("We check rental types at every functions related rental logics").
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/45191-h-04-lack-of-differentiation-between-rental-types-leads-to-l.sol";

// Patch verification for finding 45191 (Coded Estate H-04).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45191-h-04-lack-of-differentiation-between-rental-types-leads-to-l_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45191PatchTest is Test {
    uint256 internal constant START = 1_700_000_000;
    uint256 internal constant END = 1_700_000_000 + 86400;
    uint256 internal constant RENTALS_SLOT = 4; // forge inspect Estate storage-layout

    /// Same attack, patched Estate: the long-term cancel no longer finds the short-term
    /// booking, so it reverts and the other users' USDC stays in the contract.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Estate estate = exploit.estate();
        Coin usdc = exploit.usdc();
        Coin junk = exploit.junk();
        assertEq(usdc.balanceOf(address(estate)), 10_000, "setup: users' USDC");

        vm.expectRevert(bytes("not reserved"));
        exploit.run();

        assertEq(usdc.balanceOf(address(exploit)), 0, "attacker got no USDC");
        assertEq(usdc.balanceOf(address(estate)), 10_000, "users' USDC intact");
        assertEq(estate.accounted(address(usdc)), 10_000, "USDC accounting intact");
        assertEq(junk.balanceOf(address(exploit)), 1000, "booking unwound with the revert");
        console2.log("patched attacker usdc", usdc.balanceOf(address(exploit)));
        console2.log("patched estate usdc", usdc.balanceOf(address(estate)));
    }

    /// A short-term booking is still refunded, in the denom it was paid in, through the
    /// type-agnostic cancel; the long-term cancel refuses it.
    function test_patched_shortTermBookingRefundedInBookedDenom() public {
        (Coin junk, Coin usdc, Estate estate) = _market();
        junk.mint(address(this), 1000);
        junk.approve(address(estate), 1000);
        estate.setReservationForShortTerm(START, END);

        vm.expectRevert(bytes("not reserved"));
        estate.cancelReservationBeforeApprovalForLongTerm(START, END);

        (address denom, uint256 amount) = estate.cancelInBookedDenom(START, END);
        assertEq(denom, address(junk), "booked denom");
        assertEq(amount, 1000, "refund amount");
        assertEq(junk.balanceOf(address(this)), 1000, "junk returned");
        assertEq(usdc.balanceOf(address(estate)), 10_000, "USDC untouched");
    }

    /// A genuine long-term rental (rentalType true, paid in the long-term denom) is still
    /// cancelled and refunded by the patched long-term cancel. The synthetic Estate has no
    /// long-term reservation function, so the rental is written into storage directly.
    function test_patched_longTermCancelStillRefundsLongTermRental() public {
        (, Coin usdc, Estate estate) = _market();
        usdc.mint(address(estate), 1000);
        estate.seed(address(usdc), 1000);
        _pushRental(address(estate), address(usdc), 1000, true, address(this), START, END);

        (address d, uint256 dep, bool longType, address tenant,,) = estate.rentals(0);
        assertEq(d, address(usdc));
        assertEq(dep, 1000);
        assertTrue(longType);
        assertEq(tenant, address(this));

        estate.cancelReservationBeforeApprovalForLongTerm(START, END);
        assertEq(usdc.balanceOf(address(this)), 1000, "long-term deposit refunded in USDC");
        assertEq(usdc.balanceOf(address(estate)), 10_000, "other users' USDC untouched");
        assertEq(estate.accounted(address(usdc)), 10_000, "accounting back to the users' 10000");
        vm.expectRevert();
        estate.rentals(0); // removed
    }

    function _market() internal returns (Coin junk, Coin usdc, Estate estate) {
        junk = new Coin();
        usdc = new Coin();
        estate = new Estate();
        usdc.mint(address(estate), 10_000);
        estate.seed(address(usdc), 10_000);
        estate.setListForShortTerm(address(junk), 1000);
        estate.setListForLongTerm(address(usdc), 1000);
    }

    function _pushRental(
        address estate,
        address denom,
        uint256 deposit,
        bool rentalType,
        address tenant,
        uint256 start,
        uint256 end
    ) internal {
        uint256 len = uint256(vm.load(estate, bytes32(RENTALS_SLOT)));
        uint256 base = uint256(keccak256(abi.encode(RENTALS_SLOT))) + len * 5; // Rental = 5 slots
        vm.store(estate, bytes32(base), bytes32(uint256(uint160(denom))));
        vm.store(estate, bytes32(base + 1), bytes32(deposit));
        // slot 2 packs rentalType (offset 0) and tenant (offset 1)
        vm.store(estate, bytes32(base + 2), bytes32((uint256(uint160(tenant)) << 8) | (rentalType ? 1 : 0)));
        vm.store(estate, bytes32(base + 3), bytes32(start));
        vm.store(estate, bytes32(base + 4), bytes32(end));
        vm.store(estate, bytes32(RENTALS_SLOT), bytes32(len + 1));
    }
}
