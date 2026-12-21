// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TermVault.redeemFromMarket
// adds the shortfall to badDebtMapping[collateral], the write Term Structure ships in
// OrderManager._redeemFromMarket. Everything else is the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/54897-baddebtmappingcollateral-can-be-unintentionally-rewrite-cant.sol";

// Patch verification for finding 54897 (badDebtMapping[collateral] assigned, not added).
// The control (the overwrite happens on the original code) is the PoC's own test,
// test/54897-baddebtmappingcollateral-can-be-unintentionally-rewrite-cant_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding54897PatchTest is Test {
    /// Same run, patched vault: the second shortfall is added, so the exploit's
    /// check that the mapping was replaced with 10 reverts and nothing is swept.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC20 coll = e.collateral();
        TermVault vault = e.vault();
        assertEq(coll.balanceOf(address(vault)), 0, "vault starts empty");
        assertEq(coll.balanceOf(address(e)), 0, "attacker starts empty");
        assertEq(vault.badDebtMapping(address(coll)), 0, "no debt yet");

        vm.expectRevert(bytes("overwritten"));
        e.run();

        // The run was rolled back: the 910 mint never stuck, and dealBadDebt never ran.
        assertEq(e.swept(), 0, "nothing swept");
        assertEq(coll.balanceOf(address(e)), 0, "attacker");
        assertEq(coll.balanceOf(address(vault)), 0, "vault");
        assertEq(vault.badDebtMapping(address(coll)), 0, "debt rolled back");
        console2.log("patched run reverted; swept");
        console2.log(e.swept());
    }

    /// Two shortfalls on one collateral accumulate. dealBadDebt pays
    /// amount * balance / recorded debt, so 10 of 910 pays 10 and leaves 900.
    function test_patched_shortfallsAccumulateAndPayTheirShare() public {
        ERC20 coll = new ERC20("COLL", 18);
        TermVault vault = new TermVault(coll);
        coll.mint(address(vault), 910 ether);

        vault.redeemFromMarket(1000 ether, 100 ether);
        assertEq(vault.badDebtMapping(address(coll)), 900 ether, "first shortfall");

        // A redeem that covers its reserve does not change the mapping.
        vault.redeemFromMarket(50 ether, 50 ether);
        assertEq(vault.badDebtMapping(address(coll)), 900 ether, "covered redeem");

        vault.redeemFromMarket(100 ether, 90 ether);
        assertEq(vault.badDebtMapping(address(coll)), 910 ether, "900 + 10");

        uint256 out = vault.dealBadDebt(address(this), address(coll), 10 ether);
        assertEq(out, 10 ether, "10 * 910 / 910");
        assertEq(coll.balanceOf(address(this)), 10 ether, "caller");
        assertEq(coll.balanceOf(address(vault)), 900 ether, "first shortfall's collateral");
        assertEq(vault.badDebtMapping(address(coll)), 900 ether, "900 remains");

        uint256 rest = vault.dealBadDebt(address(this), address(coll), 900 ether);
        assertEq(rest, 900 ether, "remainder");
        assertEq(coll.balanceOf(address(vault)), 0, "vault empty");
        assertEq(coll.balanceOf(address(this)), 910 ether, "both slices paid");
        assertEq(vault.badDebtMapping(address(coll)), 0, "cleared");

        vm.expectRevert(bytes("no debt"));
        vault.dealBadDebt(address(this), address(coll), 1);

        console2.log("fair payout for 10 of 910");
        console2.log(out);
        console2.log("remainder");
        console2.log(rest);
    }
}
