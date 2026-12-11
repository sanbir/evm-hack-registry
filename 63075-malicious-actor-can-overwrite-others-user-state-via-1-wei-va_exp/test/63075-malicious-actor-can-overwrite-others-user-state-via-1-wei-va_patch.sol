// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SuperVault._update no longer
// copies the sender's whole SuperVaultState onto the recipient; it calls
// strategy.moveAccumulatorOnTransfer(from, to, shares), the fix Superform shipped in
// v2-periphery commit fa0332a3. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/63075-malicious-actor-can-overwrite-others-user-state-via-1-wei-va.sol";

// Patch verification for finding 63075 (SuperVault share transfer clones redeem state).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63075-malicious-actor-can-overwrite-others-user-state-via-1-wei-va_exp.sol.
//
// Run: forge test --offline -vv
contract SuperVaultStateOverwritePatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant VICTIM = 0x0000000000000000000000000000000000000B0b;
    address internal constant BOB = address(0xB0B2);
    uint256 internal constant DEPOSIT = 100 ether;

    MiniToken internal asset;
    SuperVaultStrategy internal strategy;
    SuperVaultEscrow internal escrow;
    SuperVault internal vault;

    function _deploy() internal {
        asset = new MiniToken("Vault Asset", "STOLEN-ASSET");
        strategy = new SuperVaultStrategy();
        escrow = new SuperVaultEscrow(address(asset));
        vault = new SuperVault();
        strategy.init(address(vault), address(escrow), address(asset));
        escrow.setStrategy(address(strategy));
        vault.initialize(address(strategy), address(escrow));
    }

    /// Same attack, patched SuperVault. The PoC's Exploit.run() now reverts at the clone
    /// claim (acct2 has nothing to claim), so the whole drain is rolled back. Then the
    /// same steps are replayed one by one to assert the harm directly: no clone, the
    /// attacker EOA gets nothing, and the victim's 100 stays in escrow.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("NOTHING_TO_CLAIM"));
        e.run();
        assertEq(e.attackerStolen(), 0, "exploit recorded no theft");

        // Step-by-step replay of Exploit.run() (this test contract plays acct1).
        _deploy();
        asset.mint(address(escrow), 2 * DEPOSIT);
        strategy.fulfillRedeem(address(this), DEPOSIT); // acct1 legit claim
        strategy.fulfillRedeem(VICTIM, DEPOSIT); // victim legit claim
        vault.mintShares(address(this), 1000);
        assertEq(asset.balanceOf(address(escrow)), 2 * DEPOSIT, "escrow holds both claims");

        // The 1-wei share transfer: shares move, the redeem claim does not.
        vault.transfer(ATTACKER, 1);
        assertEq(vault.balanceOf(ATTACKER), 1, "1 wei share delivered");
        assertEq(strategy.claimableWithdraw(ATTACKER), 0, "maxWithdraw NOT cloned onto acct2");
        assertEq(strategy.claimableWithdraw(address(this)), DEPOSIT, "acct1 claim unchanged");

        // acct1's own claim still pays out; the clone claim has nothing to take.
        strategy.claim(address(this), address(this));
        assertEq(asset.balanceOf(address(this)), DEPOSIT, "acct1 recovered its own deposit");
        vm.expectRevert(bytes("NOTHING_TO_CLAIM"));
        strategy.claim(ATTACKER, ATTACKER);

        assertEq(asset.balanceOf(ATTACKER), 0, "attacker EOA stole nothing");
        assertEq(asset.balanceOf(address(escrow)), DEPOSIT, "victim's 100 still in escrow");
        assertEq(strategy.claimableWithdraw(VICTIM), DEPOSIT, "victim claim still backed");

        // The victim can still claim in full.
        strategy.claim(VICTIM, VICTIM);
        assertEq(asset.balanceOf(VICTIM), DEPOSIT, "victim paid in full");
        assertEq(asset.balanceOf(address(escrow)), 0, "escrow settled exactly");
    }

    /// Honest transfers still work: shares move, the cost-basis accumulators move
    /// pro-rata, and the recipient's own fulfilled redeem (Scenario 2 of the finding)
    /// is left intact and still claimable. Zero-value transfers are a no-op.
    function test_patched_transferMovesCostBasisKeepsRecipientClaim() public {
        _deploy();
        asset.mint(address(escrow), 150 ether);
        strategy.fulfillRedeem(address(this), DEPOSIT); // sender: accumulators 100e18 / 100e18
        strategy.fulfillRedeem(BOB, 50 ether); // recipient has his own fulfilled 50
        vault.mintShares(address(this), 1000);

        ISuperVaultStrategy.SuperVaultState memory bobBefore = strategy.getSuperVaultState(BOB);

        vault.transfer(BOB, 40);
        assertEq(vault.balanceOf(address(this)), 960, "sender shares");
        assertEq(vault.balanceOf(BOB), 40, "recipient shares");

        ISuperVaultStrategy.SuperVaultState memory me = strategy.getSuperVaultState(address(this));
        ISuperVaultStrategy.SuperVaultState memory bob = strategy.getSuperVaultState(BOB);
        // Accumulators moved pro-rata (cost basis per share 1:1 here, so 40 basis for 40 shares).
        assertEq(me.accumulatorShares, DEPOSIT - 40, "sender accumulatorShares");
        assertEq(me.accumulatorCostBasis, DEPOSIT - 40, "sender accumulatorCostBasis");
        assertEq(bob.accumulatorShares, bobBefore.accumulatorShares + 40, "recipient accumulatorShares");
        assertEq(bob.accumulatorCostBasis, bobBefore.accumulatorCostBasis + 40, "recipient accumulatorCostBasis");
        // Redeem fields untouched on both sides: no overwrite of Bob's state.
        assertEq(bob.maxWithdraw, 50 ether, "recipient maxWithdraw kept (not overwritten)");
        assertEq(bob.averageWithdrawPrice, bobBefore.averageWithdrawPrice, "recipient withdraw price kept");
        assertEq(bob.pendingRedeemRequest, bobBefore.pendingRedeemRequest, "recipient pending kept");
        assertEq(me.maxWithdraw, DEPOSIT, "sender maxWithdraw kept");

        // Zero-value transfer is an accounting no-op.
        vault.transfer(BOB, 0);
        assertEq(strategy.getSuperVaultState(BOB).accumulatorShares, bobBefore.accumulatorShares + 40, "0 transfer no-op");

        // Both fulfilled claims still pay exactly what they should.
        assertEq(strategy.claim(BOB, BOB), 50 ether, "Bob claims his own 50");
        assertEq(strategy.claim(address(this), address(this)), DEPOSIT, "sender claims its own 100");
        assertEq(asset.balanceOf(address(escrow)), 0, "escrow settled exactly");
    }
}
