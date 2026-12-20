// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SHToken.burn requires
// BURNER_ROLE, the fix SuperHedge shipped in v1-core commit 120bb62. The role is
// granted to a named PRODUCT constant instead of whoever deploys the token
// (SuperHedge grants it to the constructor's product argument). Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/52313-hal-06-anyone-can-burn-shtoken-from-other-users-halborn-supe.sol";

// Patch verification for finding 52313 (Halborn HAL-06, SuperHedge SHToken.burn).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/52313-hal-06-anyone-can-burn-shtoken-from-other-users-halborn-supe_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding52313PatchTest is Test {
    address internal constant ALICE = 0x2222222222222222222222222222222222222222;
    address internal constant BOB = 0x3333333333333333333333333333333333333333;

    /// Same attack, patched SHToken: Exploit.burn(Alice, 10) reverts on BURNER_ROLE,
    /// so run() rolls back and Alice's 10 is never destroyed.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("missing role"));
        e.run();
        assertEq(address(e.token()), address(0), "token deploy rolled back");
        assertEq(address(e.marker()), address(0), "marker deploy rolled back");
    }

    /// The product can still burn a holder's tokens; a third party cannot.
    function test_patched_productBurnsAndOthersCannot() public {
        SHToken token = new SHToken();
        token.mint(ALICE, 10 ether);
        assertEq(token.balanceOf(ALICE), 10 ether, "alice minted 10");

        vm.prank(BOB);
        vm.expectRevert(bytes("missing role"));
        token.burn(ALICE, 10 ether);
        assertEq(token.balanceOf(ALICE), 10 ether, "alice keeps 10");
        assertEq(token.burned(), 0, "nothing burned");

        vm.prank(token.PRODUCT());
        token.burn(ALICE, 4 ether);
        assertEq(token.balanceOf(ALICE), 6 ether, "product burned 4");
        assertEq(token.burned(), 4 ether, "burned records 4");

        vm.prank(token.PRODUCT());
        vm.expectRevert(bytes("Amount must be greater than zero"));
        token.burn(ALICE, 0);

        vm.prank(token.PRODUCT());
        vm.expectRevert(bytes("Insufficient balance"));
        token.burn(ALICE, 7 ether);
        assertEq(token.balanceOf(ALICE), 6 ether, "alice still holds 6");
    }
}
