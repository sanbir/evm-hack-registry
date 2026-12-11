// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GroupVault._transferGroups
// reverts with InsufficientBalance when the live groups cannot cover the requested
// amount, the check Radius shipped in evmauth-core commit 54a99e3. Everything else,
// including the Exploit and the attack it runs, is the vulnerable file unchanged.
import {
    Collateral,
    GroupVault,
    Exploit
} from "../patch/src/test/62867-missing-debt-validation-in-group-transfer-function-trailofbi.sol";

// Patch verification for finding 62867 (missing debt validation in the group transfer).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62867-missing-debt-validation-in-group-transfer-function-trailofbi_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62867PatchTest is Test {
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);

    function _blocked() internal pure returns (bytes memory) {
        // Alice has 3 live tokens, the transfer asks for 4.
        return abi.encodeWithSelector(GroupVault.InsufficientBalance.selector, ALICE, 3, 4, 1);
    }

    /// Same attack, patched vault: the transfer of 4 with only 3 live tokens reverts,
    /// so no collateral leaves the vault and neither ledger changes.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Collateral collateral = e.collateral();
        GroupVault vault = e.vault();

        vm.expectRevert(_blocked());
        e.run();

        assertEq(collateral.balanceOf(address(e)), 0, "recipient got no COLL");
        assertEq(vault.erc1155Balance(address(e), 1), 0, "recipient not credited");
        assertEq(vault.groupSum(address(e), 1), 0, "no groups moved");

        // The same steps run one by one against a funded pool: the 500 COLL stay put.
        collateral.mint(address(vault), 500 ether);
        vault.seed(ALICE, 1);
        vm.expectRevert(_blocked());
        vault.transfer(ALICE, address(e), 1, 4);

        assertEq(collateral.balanceOf(address(vault)), 500 ether, "pool intact");
        assertEq(collateral.balanceOf(address(e)), 0, "nothing released");
        assertEq(vault.erc1155Balance(ALICE, 1), 5, "alice balance unchanged");
        assertEq(vault.groupSum(ALICE, 1), 5, "alice groups unchanged");
        assertEq(vault.erc1155Balance(address(e), 1), 0, "recipient not credited");
        assertEq(vault.debtLeft(), 0, "no debt recorded");
    }

    /// A transfer the live groups can cover still goes through: all 3 live tokens move
    /// with their expiry, 300 COLL is released, and the expired group is pruned.
    function test_patched_liveTransferStillWorks() public {
        Collateral collateral = new Collateral();
        GroupVault vault = new GroupVault(collateral);
        collateral.mint(address(vault), 500 ether);
        vault.seed(ALICE, 1);

        vault.transfer(ALICE, BOB, 1, 3);

        assertEq(collateral.balanceOf(BOB), 300 ether, "300 COLL released");
        assertEq(collateral.balanceOf(address(vault)), 200 ether, "pool keeps 200");
        assertEq(vault.erc1155Balance(BOB, 1), 3, "bob credited 3");
        assertEq(vault.groupSum(BOB, 1), 3, "bob's groups back all 3");
        assertEq(vault.erc1155Balance(ALICE, 1), 2, "alice keeps 2 on the token ledger");
        assertEq(vault.groupSum(ALICE, 1), 0, "expired group pruned");
        assertEq(vault.debtLeft(), 0, "no debt");
    }

    /// A partial transfer splits the live group: 2 move, 1 stays with Alice.
    function test_patched_partialGroupTransfer() public {
        Collateral collateral = new Collateral();
        GroupVault vault = new GroupVault(collateral);
        collateral.mint(address(vault), 500 ether);
        vault.seed(ALICE, 1);

        vault.transfer(ALICE, BOB, 1, 2);

        assertEq(collateral.balanceOf(BOB), 200 ether, "200 COLL released");
        assertEq(vault.groupSum(BOB, 1), 2, "bob's groups back 2");
        assertEq(vault.groupSum(ALICE, 1), 1, "alice keeps 1 live token");
        assertEq(vault.debtLeft(), 0, "no debt");
    }
}
