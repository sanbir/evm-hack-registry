// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): setFunctionFeeConfig
// reverts with NotOwner unless msg.sender is the owner, the onlyOwner gate
// OctoDeFi shipped in PR 12. Everything else is the vulnerable file, including
// FeeControllerFixed and the Exploit.
import "../patch/src/test/61597-missing-access-control-on-critical-feecontroller-setters-cyf.sol";

// Patch verification for finding 61597 (FeeController.setFunctionFeeConfig has no onlyOwner).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61597-missing-access-control-on-critical-feecontroller-setters-cyf_exp.sol.
//
// Run offline: forge test --offline -vv
contract FeeControllerPatchTest is Test {
    /// Same attack, patched FeeController: setFunctionFeeConfig reverts with
    /// NotOwner, so the 100% fee is never stored and the executor takes 0.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset token = e.token();
        FeeController fees = e.fees();
        Vault vault = e.vault();
        Depositor user = e.user();

        assertEq(fees.owner(), address(0xB0B), "owner is the protocol admin");
        assertTrue(fees.owner() != address(e), "deployer is not the owner");

        vm.expectRevert(NotOwner.selector);
        e.run();

        (, uint256 pct) = fees.functionFeeConfigs(vault.deposit.selector);
        assertEq(pct, 0, "fee stays 0");
        assertEq(e.taken(), 0, "executor recorded 0");
        assertEq(token.balanceOf(address(e)), 0, "executor holds 0");
        assertEq(token.balanceOf(address(vault)), 0, "vault holds 0");
        assertEq(token.balanceOf(address(user)), 0, "mint rolled back with run()");
        console2.log("patched fee bps", pct);
        console2.log("patched executor balance", token.balanceOf(address(e)));
        console2.log("patched vault balance", token.balanceOf(address(vault)));
    }

    /// The owner still sets a 100 bps deposit fee. A 100e18 deposit then pays
    /// the caller 1e18 and leaves 99e18 in the vault. A non-owner cannot write.
    function test_patched_ownerSetsFeeAndDepositPaysIt() public {
        Asset token = new Asset();
        FeeController fees = new FeeController();
        Vault vault = new Vault(token, fees);
        Depositor user = new Depositor();

        vm.expectRevert(NotOwner.selector);
        fees.setFunctionFeeConfig(vault.deposit.selector, FeeType.Percent, 10000);
        (, uint256 pctBefore) = fees.functionFeeConfigs(vault.deposit.selector);
        assertEq(pctBefore, 0, "non-owner did not set the fee");

        vm.prank(fees.owner());
        fees.setFunctionFeeConfig(vault.deposit.selector, FeeType.Percent, 100);
        (, uint256 pct) = fees.functionFeeConfigs(vault.deposit.selector);
        assertEq(pct, 100, "owner set 100 bps");

        token.mint(address(user), 100 ether);
        user.approveToken(address(token), address(vault), 100 ether);
        vault.deposit(address(user), 100 ether);

        assertEq(token.balanceOf(address(this)), 1 ether, "caller received 1 percent");
        assertEq(token.balanceOf(address(vault)), 99 ether, "vault kept the rest");
        assertEq(token.balanceOf(address(user)), 0, "user deposited 100e18");
        console2.log("owner fee paid", token.balanceOf(address(this)));
        console2.log("owner vault kept", token.balanceOf(address(vault)));
    }
}
