// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeeVault.withdraw()
// sends L2 fees with RECIPIENT.call and requires success, as Optimism shipped in
// PR 6565. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/54655-vault-s-totalprocessed-count-can-be-inaccurately-increased-b.sol";

/// @dev Honest L2 recipient: accepts ETH and returns immediately.
contract HonestRecipient {
    receive() external payable {}
}

// Patch verification for finding 54655 (FeeVault.totalProcessed inflated without sending funds).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/54655-vault-s-totalprocessed-count-can-be-inaccurately-increased-b_exp.sol.
//
// Run offline: forge test --offline -vv
contract FeeVaultTotalProcessedPatchTest is Test {
    /// Same attack, patched vault: the failed L2 send reverts withdraw(), so the
    /// premature totalProcessed credit is rolled back and no PHANTOM is minted.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        vm.deal(address(exploit), 10 ether);
        BaseFeeVault vault = exploit.feeVault();
        GasHeavyRecipient recipient = exploit.recipient();
        PhantomMarker marker = exploit.marker();

        vm.expectRevert(bytes("FeeVault: failed to send ETH to L2 fee recipient"));
        exploit.run();

        // run() rolled back with the revert: vault never funded, nothing minted.
        assertEq(vault.totalProcessed(), 0, "totalProcessed stays 0");
        assertEq(address(vault).balance, 0, "reverted run left the vault unfunded");
        assertEq(address(recipient).balance, 0, "recipient got nothing");
        assertEq(marker.balanceOf(exploit.attacker()), 0, "no PHANTOM minted");
        assertEq(marker.totalSupply(), 0, "marker supply 0");

        // Same limited-gas withdraw against a funded vault: accounting stays honest.
        vm.deal(address(vault), 10 ether);
        vm.expectRevert(bytes("FeeVault: failed to send ETH to L2 fee recipient"));
        vault.withdraw{gas: 1_000_000}();
        assertEq(vault.totalProcessed(), 0, "failed send does not inflate totalProcessed");
        assertEq(address(vault).balance, 10 ether, "funds stay in the vault");
        assertEq(address(recipient).balance, 0, "recipient still empty");
        console2.log("patched totalProcessed", vault.totalProcessed());
        console2.log("patched vault balance", address(vault).balance);
    }

    /// An honest L2 withdraw still sends the vault balance and counts it once.
    function test_patched_withdrawSendsBalanceAndCountsIt() public {
        HonestRecipient recipient = new HonestRecipient();
        BaseFeeVault vault = new BaseFeeVault(address(recipient), 2 ether, FeeVault.WithdrawalNetwork.L2);
        vm.deal(address(vault), 10 ether);

        vault.withdraw();

        assertEq(vault.totalProcessed(), 10 ether, "counted the disbursed 10 ETH");
        assertEq(address(vault).balance, 0, "vault emptied");
        assertEq(address(recipient).balance, 10 ether, "recipient received 10 ETH");

        // Below the minimum, withdraw still reverts and does not change accounting.
        vm.deal(address(vault), 1 ether);
        vm.expectRevert(bytes("FeeVault: withdrawal amount must be greater than minimum withdrawal amount"));
        vault.withdraw();
        assertEq(vault.totalProcessed(), 10 ether, "failed min-amount check leaves the count");
        assertEq(address(vault).balance, 1 ether, "dust stays in the vault");
        console2.log("honest withdraw totalProcessed", vault.totalProcessed());
        console2.log("honest recipient balance", address(recipient).balance);
    }
}
