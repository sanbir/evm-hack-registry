// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BandoRouterV1.requestService
// forwards the whole payment (weiAmount + feeAmount) to the escrow, and BandoFulfillableV1
// books the fee in _accumulatedFees with a manager-only withdrawAccumulatedFees, the fix
// Bando shipped in commit e6dbaf7. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/45849-fund-locked-due-to-lack-of-an-implementation-for-withdrawing.sol";

contract FeeBeneficiary {
    receive() external payable {}
}

// Patch verification for finding 45849 (service fee stranded in BandoRouterV1).
// The control (the fee is stuck on the original code) is the PoC's own test,
// test/45849-fund-locked-due-to-lack-of-an-implementation-for-withdrawing_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45849PatchTest is Test {
    uint256 internal constant FEE = 1 ether;
    uint256 internal constant WEI_AMOUNT = 2 ether;
    uint256 internal constant SERVICE_ID = 1;

    function _request() internal view returns (FulFillmentRequest memory) {
        return FulFillmentRequest({payer: payable(address(this)), weiAmount: WEI_AMOUNT, fiatAmount: 100, serviceRef: "gift"});
    }

    /// Same run, patched code: the fee travels to the escrow with the principal, so the
    /// exploit's check that the escrow holds only the principal fails and the run reverts.
    /// The same request outside the exploit leaves 0 in the router and the fee withdrawable.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(this), 10 ether);

        vm.expectRevert(bytes("escrow should hold only the principal"));
        e.run{value: WEI_AMOUNT + FEE}();
        assertEq(e.stuckFees(), 0, "nothing recorded stuck");

        // The same flow (deploy escrow and router, 1 ETH fee, pay 2 + 1 ETH) on the patched code.
        BandoFulfillableV1 escrow = new BandoFulfillableV1();
        BandoRouterV1 router = new BandoRouterV1(payable(address(escrow)));
        FeeBeneficiary beneficiary = new FeeBeneficiary();
        router.setService(SERVICE_ID, FEE, payable(address(beneficiary)));
        router.requestService{value: WEI_AMOUNT + FEE}(SERVICE_ID, _request());

        assertEq(address(router).balance, 0, "no fee stranded in the router");
        assertEq(address(escrow).balance, WEI_AMOUNT + FEE, "escrow holds principal + fee");
        assertEq(escrow._accumulatedFees(SERVICE_ID), FEE, "fee booked for the service");

        escrow.withdrawAccumulatedFees(SERVICE_ID, payable(address(beneficiary)));
        assertEq(address(beneficiary).balance, FEE, "beneficiary received the 1 ETH fee");
        assertEq(escrow._accumulatedFees(SERVICE_ID), 0, "fee ledger cleared");
        assertEq(address(escrow).balance, WEI_AMOUNT, "principal stays escrowed");
        console2.log("router balance after request", address(router).balance);
        console2.log("fee paid to beneficiary", address(beneficiary).balance);
    }

    /// Honest flows still work: a zero-fee service deposits exactly weiAmount and books no
    /// fee, fees accumulate across requests, the payment must still match weiAmount + fee,
    /// and only the escrow's manager can withdraw (and only when there is something to withdraw).
    function test_patched_feesAccrueAndOnlyManagerWithdraws() public {
        vm.deal(address(this), 20 ether);
        BandoFulfillableV1 escrow = new BandoFulfillableV1();
        BandoRouterV1 router = new BandoRouterV1(payable(address(escrow)));
        FeeBeneficiary beneficiary = new FeeBeneficiary();

        // Zero-fee service: unchanged behaviour.
        router.setService(2, 0, payable(address(beneficiary)));
        assertTrue(router.requestService{value: WEI_AMOUNT}(2, _request()), "zero-fee request");
        assertEq(address(escrow).balance, WEI_AMOUNT, "principal only");
        assertEq(escrow._accumulatedFees(2), 0, "no fee booked");
        vm.expectRevert(bytes("No fees to withdraw"));
        escrow.withdrawAccumulatedFees(2, payable(address(beneficiary)));

        // The payment check is unchanged: weiAmount alone is rejected for a 1 ETH fee.
        router.setService(SERVICE_ID, FEE, payable(address(beneficiary)));
        vm.expectRevert(BandoRouterV1.AmountMismatch.selector);
        router.requestService{value: WEI_AMOUNT}(SERVICE_ID, _request());

        // Two paid requests: 2 ETH of fees accumulate in the escrow, none in the router.
        router.requestService{value: WEI_AMOUNT + FEE}(SERVICE_ID, _request());
        router.requestService{value: WEI_AMOUNT + FEE}(SERVICE_ID, _request());
        assertEq(address(router).balance, 0, "router keeps nothing");
        assertEq(escrow._accumulatedFees(SERVICE_ID), 2 * FEE, "two fees booked");
        assertEq(escrow.received(), 3 * WEI_AMOUNT + 2 * FEE, "escrow received every payment");

        // Only the manager (the escrow's deployer) can withdraw.
        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("Caller is not the manager"));
        escrow.withdrawAccumulatedFees(SERVICE_ID, payable(address(0xBEEF)));

        escrow.withdrawAccumulatedFees(SERVICE_ID, payable(address(beneficiary)));
        assertEq(address(beneficiary).balance, 2 * FEE, "both fees paid out");
        assertEq(address(escrow).balance, 3 * WEI_AMOUNT, "three principals stay escrowed");
    }
}
