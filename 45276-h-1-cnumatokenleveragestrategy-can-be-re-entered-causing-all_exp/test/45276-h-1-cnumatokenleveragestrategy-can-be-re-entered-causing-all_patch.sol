// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CNuma.leverageStrategy only
// accepts the market's own cToken pair registered on the vault as collateral, the fix
// Numa shipped in PR #3. Everything else is byte-for-byte the vulnerable file, including
// the Exploit, FakeCollateral and the attack they run.
import "../patch/src/test/45276-h-1-cnumatokenleveragestrategy-can-be-re-entered-causing-all.sol";

/// An honest collateral cToken: mint() credits the caller, transfer() moves balance and never
/// calls back. Registered on the vault as cLst in the functionality test.
contract HonestCollateral is ICollateral {
    mapping(address => uint256) public balanceOf;

    function mint(uint256 amount) external returns (uint256) {
        balanceOf[msg.sender] += amount;
        return 0;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

// Patch verification for finding 45276 (CNumaToken.leverageStrategy reentered through a
// caller-chosen collateral token). The control (the attack succeeds on the original code)
// is the PoC's own test,
// test/45276-h-1-cnumatokenleveragestrategy-can-be-re-entered-causing-all_exp.sol.
//
// Run offline: cd 45276-h-1-cnumatokenleveragestrategy-can-be-re-entered-causing-all_exp && forge test --offline -vv
contract LeverageStrategyPatchTest is Test {
    /// Same attack, patched cNuma: FakeCollateral is not the registered cLst, so the first
    /// leverageStrategy call reverts before anything is borrowed and the vault keeps 11 LST.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Lst lst = e.lst();
        Vault vault = e.vault();
        assertEq(lst.balanceOf(address(vault)), 11 ether, "setup: vault holds 11 LST");

        vm.expectRevert(bytes("invalid collateral"));
        e.run();

        assertEq(lst.balanceOf(address(vault)), 11 ether, "vault keeps all 11 LST");
        assertEq(lst.balanceOf(address(e.cNuma())), 0, "nothing stuck in cNuma");
        assertEq(vault.leverageDebt(), 0, "no debt booked");
        assertEq(vault.lastRepaid(), 0, "no repay ran");
        assertFalse(e.fake().entered(), "the fake collateral never got control");
    }

    /// leverageStrategy still works with the registered collateral: the vault lends 10 LST,
    /// the user receives collateral, and the flash borrow is repaid in full.
    function test_patched_leverageWithRegisteredCollateralRepaysVault() public {
        Lst lst = new Lst();
        Vault vault = new Vault(lst);
        CNuma cNuma = new CNuma(vault, lst);
        HonestCollateral cLst = new HonestCollateral();
        vault.setCNuma(address(cNuma));
        vault.setCLst(address(cLst));
        lst.mint(address(vault), 11 ether);

        address user = makeAddr("user");
        vm.prank(user);
        cNuma.leverageStrategy(0, 10 ether, address(cLst), 0);

        assertEq(lst.balanceOf(address(vault)), 11 ether, "vault repaid in full");
        assertEq(lst.balanceOf(address(cNuma)), 0, "nothing left in cNuma");
        assertEq(vault.lastRepaid(), 10 ether, "the 10 LST flash debt was repaid");
        assertEq(vault.leverageDebt(), 0, "debt settled");
        assertEq(cLst.balanceOf(user), 1, "user received the collateral");
    }

    /// Any other collateral is rejected, honest or not, until it is the registered cLst.
    function test_patched_unregisteredCollateralRejected() public {
        Lst lst = new Lst();
        Vault vault = new Vault(lst);
        CNuma cNuma = new CNuma(vault, lst);
        HonestCollateral cLst = new HonestCollateral();
        HonestCollateral other = new HonestCollateral();
        vault.setCNuma(address(cNuma));
        vault.setCLst(address(cLst));
        lst.mint(address(vault), 11 ether);

        vm.expectRevert(bytes("invalid collateral"));
        cNuma.leverageStrategy(0, 10 ether, address(other), 0);
        assertEq(lst.balanceOf(address(vault)), 11 ether, "vault untouched");
    }
}
