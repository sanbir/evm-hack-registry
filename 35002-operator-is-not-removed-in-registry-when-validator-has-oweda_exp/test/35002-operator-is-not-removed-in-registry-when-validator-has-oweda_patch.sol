// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CasimirManager.withdrawValidator
// calls registry.removeOperatorValidator for every operator of the validator whether or not
// anything is owed, with recoverAmount 0 when the full 32 ETH came back (Cyfrin's
// recommendation). Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/35002-operator-is-not-removed-in-registry-when-validator-has-oweda.sol";

// Patch verification for finding 35002 (Casimir: operator not removed when owedAmount == 0).
// The control (the removed operator stays counted and is paid on the original code) is the
// PoC's own test, test/35002-operator-is-not-removed-in-registry-when-validator-has-oweda_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35002PatchTest is Test {
    address internal constant OLD_OPERATOR = 0x2222222222222222222222222222222222222222;
    address internal constant KEEPER_OPERATOR = 0x3333333333333333333333333333333333333333;

    /// Same run, patched manager: the full 32 ETH withdrawal removes operator 1, so the
    /// exploit's check that the registry still counts it fails and nothing is paid to it.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken token = e.token();
        CasimirRegistry registry = e.registry();
        CasimirManager manager = e.manager();

        vm.expectRevert(bytes("registry dropped the removed operator"));
        e.run();

        // The run was rolled back: the removed operator got nothing, the reward is still held.
        assertEq(token.balanceOf(OLD_OPERATOR), 0, "removed operator not paid");
        assertEq(manager.paidRemoved(), 0, "no share computed for the removed operator");
        assertEq(token.balanceOf(address(manager)), 4 ether, "reward still in the manager");

        // The same steps the exploit takes, outside the reverting checks: after the 32 ETH
        // return the operator is gone and the 4 ETH reward goes to the operator still counted.
        registry.seedOperator(manager.REMOVED(), OLD_OPERATOR);
        registry.seedOperator(manager.KEEPER(), KEEPER_OPERATOR);
        manager.seedValidator(7, manager.REMOVED());
        vm.expectCall(
            address(registry), abi.encodeCall(CasimirRegistry.removeOperatorValidator, (1, 7, 0))
        );
        manager.withdrawValidator(7, 32 ether);
        assertEq(manager.countedAfterExit(), 0, "operator removed after full return");
        assertEq(registry.validatorCount(1), 0, "validatorCount");
        assertEq(registry.totalValidatorCount(), 1, "only the remaining operator is counted");

        manager.distribute(4 ether);
        assertEq(manager.paidRemoved(), 0, "removed operator's share");
        assertEq(token.balanceOf(OLD_OPERATOR), 0, "removed operator balance");
        assertEq(token.balanceOf(KEEPER_OPERATOR), 4 ether, "remaining operator gets the full reward");
        console2.log("patched: removed operator paid", token.balanceOf(OLD_OPERATOR));
        console2.log("patched: remaining operator paid", token.balanceOf(KEEPER_OPERATOR));
    }

    /// A short return still recovers collateral exactly as before: owedAmount / 4, capped at
    /// 4 collateral units, and the operator is removed in the same call.
    function test_patched_shortfallStillRecoversAndRemoves() public {
        RewardToken token = new RewardToken();
        CasimirRegistry registry = new CasimirRegistry();
        CasimirManager manager = new CasimirManager(token, registry);
        registry.seedOperator(1, OLD_OPERATOR);
        registry.seedOperator(2, KEEPER_OPERATOR);
        registry.seedOperator(3, address(0xBEEF));

        // 30 ETH back: 2 ETH owed, recoverAmount 0.5 ETH.
        manager.seedValidator(7, 1);
        vm.expectCall(
            address(registry), abi.encodeCall(CasimirRegistry.removeOperatorValidator, (1, 7, 0.5 ether))
        );
        manager.withdrawValidator(7, 30 ether);
        assertEq(registry.validatorCount(1), 0, "short validator's operator removed");

        // 20 ETH back: 12 ETH owed, capped at 4 * collateralUnit = 4 ETH, recoverAmount 1 ETH.
        manager.seedValidator(8, 2);
        vm.expectCall(
            address(registry), abi.encodeCall(CasimirRegistry.removeOperatorValidator, (2, 8, 1 ether))
        );
        manager.withdrawValidator(8, 20 ether);
        assertEq(registry.validatorCount(2), 0, "capped recovery, operator removed");

        // Operator 3 was never withdrawn and is the only one left.
        assertEq(registry.validatorCount(3), 1, "untouched operator still counted");
        assertEq(registry.totalValidatorCount(), 1, "total");
    }
}
