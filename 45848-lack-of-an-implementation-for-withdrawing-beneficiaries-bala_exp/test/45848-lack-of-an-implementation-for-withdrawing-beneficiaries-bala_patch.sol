// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BandoFulfillmentManagerV1 gets
// beneficiaryWithdraw(serviceID, token), callable by the service's fulfiller, which forwards
// to the escrow; the escrow pays the beneficiary recorded in the registry. This is the gate
// Bando's upgraded manager (BandoFulfillmentManagerV1_1.beneficiaryWithdrawERC20) uses.
// Everything else, including the Exploit and the run it performs, is the vulnerable file.
import "../patch/src/test/45848-lack-of-an-implementation-for-withdrawing-beneficiaries-bala.sol";

// Patch verification for finding 45848 (fulfilled beneficiary balance cannot be withdrawn).
// The control (the balance stays stuck on the original code) is the PoC's own test,
// test/45848-lack-of-an-implementation-for-withdrawing-beneficiaries-bala_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45848PatchTest is Test {
    address internal constant BENEFICIARY = 0x2222222222222222222222222222222222222222;
    uint256 internal constant LOCKED = 1000 ether;
    uint256 internal constant SERVICE_ID = 1;

    MockToken internal token;
    FulfillableRegistry internal registry;
    BandoERC20FulfillableV1 internal escrow;
    BandoFulfillmentManagerV1 internal manager;

    /// Same deployment and fulfillment as Exploit.run(), with this contract as the
    /// fulfiller that registered the service and paid for it.
    function _deployAndFulfill() internal {
        token = new MockToken();
        registry = new FulfillableRegistry();
        escrow = new BandoERC20FulfillableV1(address(registry));
        manager = new BandoFulfillmentManagerV1(address(escrow));
        escrow.setManager(address(manager));
        registry.setService(SERVICE_ID, payable(BENEFICIARY));

        token.mint(address(this), LOCKED);
        token.approve(address(manager), LOCKED);
        manager.registerFulfillment(SERVICE_ID, address(token), LOCKED);
        assertEq(token.balanceOf(address(escrow)), LOCKED, "precondition: 1000 BAND in the escrow");
    }

    /// Same run, patched manager: the manager withdraw now exists and pays the beneficiary,
    /// so run()'s own "funds stay stuck" check fails and the whole run reverts.
    /// Then the same calls replayed step by step: the balance is released, not stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("manager withdraw should not exist"));
        e.run();

        _deployAndFulfill();

        // Step 1 of the run: a direct call to the escrow is still refused (manager only).
        (bool directOk,) = address(escrow).call(
            abi.encodeWithSignature("beneficiaryWithdraw(uint256,address)", SERVICE_ID, address(token))
        );
        assertFalse(directOk, "escrow still accepts only the manager");

        // Step 2 of the run: the manager call now exists and goes through.
        (bool mgrOk,) = address(manager).call(
            abi.encodeWithSignature("beneficiaryWithdraw(uint256,address)", SERVICE_ID, address(token))
        );
        assertTrue(mgrOk, "manager withdraw exists and succeeds for the fulfiller");

        // The harm is gone: nothing is left stuck, the beneficiary holds the 1000 BAND.
        assertEq(token.balanceOf(address(escrow)), 0, "escrow released everything");
        assertEq(escrow._releaseablePools(address(token)), 0, "pool cleared");
        assertEq(token.balanceOf(BENEFICIARY), LOCKED, "beneficiary paid 1000 BAND");
        assertEq(token.balanceOf(address(this)), 0, "caller received nothing");
    }

    /// Only the service's fulfiller can trigger the release, the money always goes to the
    /// registered beneficiary, and an empty pool cannot be withdrawn twice.
    function test_patched_onlyFulfillerReleasesToBeneficiary() public {
        _deployAndFulfill();

        address stranger = makeAddr("stranger");
        vm.prank(stranger);
        vm.expectRevert(bytes("Only the fulfiller can withdraw"));
        manager.beneficiaryWithdraw(SERVICE_ID, address(token));

        // A service id the caller did not register is refused too.
        vm.expectRevert(bytes("Only the fulfiller can withdraw"));
        manager.beneficiaryWithdraw(2, address(token));
        assertEq(token.balanceOf(address(escrow)), LOCKED, "nothing moved by refused calls");

        manager.beneficiaryWithdraw(SERVICE_ID, address(token));
        assertEq(token.balanceOf(BENEFICIARY), LOCKED, "beneficiary paid");
        assertEq(token.balanceOf(stranger), 0, "stranger got nothing");

        vm.expectRevert(bytes("There is no balance to release."));
        manager.beneficiaryWithdraw(SERVICE_ID, address(token));
    }

    /// The fulfillment path is unchanged: a second fulfillment credits the pool again and is
    /// released in full.
    function test_patched_registerFulfillmentStillWorks() public {
        _deployAndFulfill();
        manager.beneficiaryWithdraw(SERVICE_ID, address(token));

        token.mint(address(this), 250 ether);
        token.approve(address(manager), 250 ether);
        manager.registerFulfillment(SERVICE_ID, address(token), 250 ether);
        assertEq(escrow._releaseablePools(address(token)), 250 ether, "pool credited again");

        manager.beneficiaryWithdraw(SERVICE_ID, address(token));
        assertEq(token.balanceOf(BENEFICIARY), LOCKED + 250 ether, "beneficiary paid both fulfillments");
        assertEq(token.balanceOf(address(escrow)), 0, "escrow empty");
    }
}
