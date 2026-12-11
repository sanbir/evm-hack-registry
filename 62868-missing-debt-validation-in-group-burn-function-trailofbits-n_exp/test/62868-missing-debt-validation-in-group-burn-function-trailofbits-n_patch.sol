// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GroupVault._burnGroupBalances
// reverts with InsufficientBalance when live groups cannot cover the whole burn, the check
// EVMAuth shipped in _deductFromBalanceRecords (commit 54a99e3). Everything else, including
// the Exploit and the attack it runs, is byte-for-byte the vulnerable file.
import {
    CollateralToken,
    Exploit,
    GroupVault
} from "../patch/src/test/62868-missing-debt-validation-in-group-burn-function-trailofbits-n.sol";

// Patch verification for finding 62868 (missing debt validation in the group burn).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62868-missing-debt-validation-in-group-burn-function-trailofbits-n_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62868PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    /// Same attack, patched vault: the burn of 4 against 2 live tokens reverts, so no
    /// collateral leaves the treasury and the position is unchanged.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        GroupVault vault = e.vault();
        CollateralToken token = e.token();

        // 2 of the 4 requested tokens could be burned from live groups.
        vm.expectRevert(abi.encodeWithSelector(GroupVault.InsufficientBalance.selector, address(e), 2, 4, 1));
        vm.prank(ATTACKER);
        e.run();

        assertEq(token.balanceOf(ATTACKER), 0, "attacker got nothing");
        assertEq(token.balanceOf(address(e)), 0, "exploit got nothing");
        assertEq(token.balanceOf(address(vault)), 0, "run rolled back, funding included");
        assertEq(vault.unsettledDebt(), 0, "no debt recorded");
        assertEq(vault.badDebt(), 0, "no bad debt");
        assertEq(vault.erc1155Balance(address(e), 1), 0, "seed rolled back with the run");

        // The same position with the treasury funded outside the reverting run: the
        // burn of 4 still reverts, and the 500 collateral and both groups stay put.
        token.mint(address(vault), 500 ether);
        vault.seed(address(this), 1);
        vm.expectRevert(abi.encodeWithSelector(GroupVault.InsufficientBalance.selector, address(this), 2, 4, 1));
        vault.burn(address(this), 1, 4);
        assertEq(token.balanceOf(address(this)), 0, "no collateral released");
        assertEq(token.balanceOf(address(vault)), 500 ether, "treasury intact");
        assertEq(vault.erc1155Balance(address(this), 1), 5, "erc1155 unchanged");
        assertEq(vault.groupBalance(address(this), 1, 0), 3, "expired group");
        assertEq(vault.groupBalance(address(this), 1, 1), 2, "live group");
        assertEq(vault.badDebt(), 0, "no bad debt");

        console2.log("patched treasury", token.balanceOf(address(vault)));
        console2.log("patched attacker", token.balanceOf(ATTACKER));
    }

    /// Honest burns that live groups can cover still work: a partial burn of 1, then the
    /// remaining live 1, each paying 100 collateral and leaving the books consistent.
    function test_patched_liveBurnStillWorks() public {
        CollateralToken token = new CollateralToken();
        GroupVault vault = new GroupVault(token);
        token.mint(address(vault), 500 ether);
        vault.seed(address(this), 1);

        vault.burn(address(this), 1, 1);
        assertEq(vault.groupBalance(address(this), 1, 1), 1, "live group partially burned");
        assertEq(token.balanceOf(address(this)), 100 ether, "100 released");

        vault.burn(address(this), 1, 1);
        assertEq(vault.groupBalance(address(this), 1, 1), 0, "live group cleared");
        assertEq(vault.groupBalance(address(this), 1, 0), 3, "expired group untouched");
        assertEq(token.balanceOf(address(this)), 200 ether, "200 released in total");
        assertEq(token.balanceOf(address(vault)), 300 ether, "treasury");
        assertEq(vault.erc1155Balance(address(this), 1), 3, "erc1155 cut by 2");
        assertEq(vault.unsettledDebt(), 0, "no debt");
        assertEq(vault.badDebt(), 0, "no bad debt");

        // With no live tokens left, even a burn of 1 is refused.
        vm.expectRevert(abi.encodeWithSelector(GroupVault.InsufficientBalance.selector, address(this), 0, 1, 1));
        vault.burn(address(this), 1, 1);

        console2.log("patched live payout", token.balanceOf(address(this)));
    }
}
