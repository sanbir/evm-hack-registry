// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy: redeemEarlyLv also floors CT and DS, the mins Cork added in
// Depeg-swap commit 70d4d02 (PR 280). The control is the PoC's own test on
// the original file.
import "../patch/src/test/53126-insufficient-slippage-protection-in-redeemearlylv-leads-to-m.sol";

// Patch verification for finding 53126 (RA-only slippage on redeemEarlyLv).
// Run offline: forge test --offline -vv
contract RedeemEarlyMevPatchTest is Test {
    /// Same attack, patched vault: the user now sets a CT floor, so the skewed
    /// redeem reverts and the user keeps the LV instead of the worse CT basket.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        User user = e.user();
        MockLV lv = e.lv();
        MockRA ra = e.ra();
        MockCT ct = e.ct();
        MockAMM amm = e.amm();
        Attacker attacker = e.attacker();

        assertEq(lv.balanceOf(address(user)), 1 ether, "setup lv");
        assertEq(ra.balanceOf(address(user)), 0, "setup user ra");
        assertEq(ct.balanceOf(address(user)), 0, "setup user ct");
        assertEq(amm.reserveRa(), 100 ether, "setup ra reserve");
        assertEq(amm.reserveCt(), 100 ether, "setup ct reserve");
        assertEq(ra.balanceOf(address(attacker)), 50 ether, "setup attacker ra");

        vm.expectRevert(bytes("InsufficientOutputAmount"));
        e.run();

        assertEq(lv.balanceOf(address(user)), 1 ether, "user keeps lv");
        assertEq(ra.balanceOf(address(user)), 0, "user ra unchanged");
        assertEq(ct.balanceOf(address(user)), 0, "user ct unchanged");
        assertEq(amm.reserveRa(), 100 ether, "pool ra restored");
        assertEq(amm.reserveCt(), 100 ether, "pool ct restored");
        assertEq(ra.balanceOf(address(attacker)), 50 ether, "attacker ra restored");
        assertEq(e.actualCt(), 0, "harm not recorded");
    }

    /// An unskewed redeem with the fair RA/CT/DS floors still pays 1 RA + 1 CT.
    function test_patched_unskewedRedeemPaysFairBasket() public {
        MockRA ra = new MockRA();
        MockCT ct = new MockCT();
        MockLV lv = new MockLV();
        MockAMM amm = new MockAMM(ra, ct);
        VaultCore vault = new VaultCore(lv, amm, ra, ct);
        User user = new User();

        amm.seed(100 ether, 100 ether);
        lv.mint(address(user), 1 ether);
        lv.mint(address(0xDEAD), 99 ether);

        RedeemEarlyResult memory result = user.redeem(vault, 1 ether, 1 ether, 1 ether, 1 ether);

        assertEq(result.raReceivedFromAmm, 1 ether, "fair ra");
        assertEq(result.ctReceivedFromAmm, 1 ether, "fair ct");
        assertEq(result.dsReceived, 1 ether, "fair ds");
        assertEq(ra.balanceOf(address(user)), 1 ether, "user ra");
        assertEq(ct.balanceOf(address(user)), 1 ether, "user ct");
        assertEq(lv.balanceOf(address(user)), 0, "lv burned");
        assertEq(amm.reserveRa(), 99 ether, "ra reserve");
        assertEq(amm.reserveCt(), 99 ether, "ct reserve");
    }
}
