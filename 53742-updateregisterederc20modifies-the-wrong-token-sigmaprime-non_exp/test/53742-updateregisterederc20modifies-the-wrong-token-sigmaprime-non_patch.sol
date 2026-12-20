// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): updateRegisteredErc20
// looks up tokenIdOf[token_address] and writes that id, the change Interest Protocol
// shipped in c48442e. Everything else is the vulnerable file, including Exploit.
import "../patch/src/test/53742-updateregisterederc20modifies-the-wrong-token-sigmaprime-non.sol";

// Patch verification for finding 53742 (updateRegisteredErc20 writes the last registered id).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53742-updateregisterederc20modifies-the-wrong-token-sigmaprime-non_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53742PatchTest is Test {
    address internal constant GOLD = address(0x1111111111111111111111111111111111110001);
    address internal constant DUST = address(0x1111111111111111111111111111111111110002);

    /// Same attack, patched Vault: the GOLD update no longer lands on DUST, so
    /// run()'s check that DUST received the new oracle reverts and no USDi is paid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LoanToken loan = e.loan();
        Vault vault = e.vault();

        vm.expectRevert(bytes("DUST did not receive the new oracle"));
        e.run();

        assertEq(e.paid(), 0, "borrow was rolled back");
        assertEq(loan.balanceOf(address(e)), 0, "attacker received nothing");
        assertEq(loan.balanceOf(address(vault)), 0, "mint inside run() was rolled back");
        assertEq(vault._tokensRegistered(), 0, "registrations inside run() were rolled back");
    }

    /// The owner can still retarget the named token: GOLD's oracle and LTV change,
    /// DUST is untouched, and a 1 DUST borrow pays the original 0.5 USDi.
    function test_patched_updateWritesNamedToken() public {
        LoanToken loan = new LoanToken();
        PriceOracle goldOracle = new PriceOracle(500 ether);
        PriceOracle dustOracle = new PriceOracle(1 ether);
        PriceOracle richOracle = new PriceOracle(1000 ether);
        Vault vault = new Vault(loan, address(this));
        vault.registerErc20(GOLD, address(goldOracle), 5000);
        vault.registerErc20(DUST, address(dustOracle), 5000);
        loan.mint(address(vault), 1000 ether);

        vault.updateRegisteredErc20(GOLD, 10000, address(richOracle), 0);
        assertEq(vault._tokenId_oracleAddress(1), address(richOracle), "GOLD oracle updated");
        assertEq(vault._tokenId_tokenLTV(1), 10000, "GOLD LTV updated");
        assertEq(vault._tokenId_oracleAddress(2), address(dustOracle), "DUST oracle untouched");
        assertEq(vault._tokenId_tokenLTV(2), 5000, "DUST LTV untouched");

        uint256 paid = vault.borrow(DUST, 1 ether);
        assertEq(paid, 0.5 ether, "1 DUST at price 1 and 50% LTV pays 0.5");
        assertEq(loan.balanceOf(address(vault)), 999.5 ether, "the 1000 was not paid");
        assertEq(loan.balanceOf(address(this)), 0.5 ether, "borrower received 0.5");
    }
}
