// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.previewDeposit takes the
// receiver and keys the entry fee off exemptionList[_receiver], the same account _deposit
// books claimableAssetFees for; deposit() previews for its _receiver; the receiver-less
// ERC4626 previewDeposit(uint256) passes address(0). This is Astrolab's own fix
// (AstrolabDAO/strats commits 30fe4db and 04dca56). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58103-h-06-fee-target-mismatch-in-deposit-mint-withdraw-redeem-and.sol";

// Patch verification for finding 58103 (As4626 entry-fee target mismatch).
// The control (the mismatch on the original code) is the PoC's own test,
// test/58103-h-06-fee-target-mismatch-in-deposit-mint-withdraw-redeem-and_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58103PatchTest is Test {
    uint256 internal constant PAID = 10_000 ether;
    uint256 internal constant SEED = 9_000 ether;

    /// Same run, patched vault. The receiver-less preview no longer applies the caller's
    /// exemption, so the run's check that the exempt account is quoted 10000 fails and
    /// nothing is deposited. The same deposit, made directly, mints exactly what the
    /// receiver-aware preview quotes and leaves no shortfall.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        Vault vault = e.vault();
        address exempt = address(e.exempt());

        vm.expectRevert(bytes("exempt preview"));
        e.run();

        // The run was rolled back: the depositor still holds its 10000, the vault only the seed.
        assertEq(asset.balanceOf(address(e)), PAID, "depositor paid nothing");
        assertEq(asset.balanceOf(address(vault)), SEED, "vault holds only the seed");
        assertEq(vault.totalSupply(), SEED, "no shares minted by the run");
        assertEq(vault.claimableAssetFees(), 0, "no fee booked");

        // The same payment (non-exempt caller, exempt receiver) now goes through one fee target.
        uint256 quoted = vault.previewDeposit(PAID, exempt);
        assertEq(quoted, PAID, "receiver is exempt: quote is the full 10000 shares");
        vm.prank(address(e));
        asset.approve(address(vault), PAID);
        vm.prank(address(e));
        uint256 minted = vault.deposit(PAID, exempt);
        assertEq(minted, quoted, "execution mints exactly the receiver's preview");
        assertEq(vault.claimableAssetFees(), 0, "no fee taken, none booked: consistent");

        uint256 position = minted * asset.balanceOf(address(vault)) / vault.totalSupply();
        assertEq(position, PAID, "10000 shares of 19000 are worth the 10000 paid");
        console2.log("patched: shares minted / position value");
        console2.log(minted);
        console2.log(position);
    }

    /// The patched vault still charges the entry fee, and books it, whenever the receiver
    /// is not exempt, whoever the caller is; the ERC4626 preview is the non-exempt quote.
    function test_patched_feeChargedAndBookedForReceiver() public {
        Asset asset = new Asset();
        Vault vault = new Vault(asset);
        ExemptAccount exempt = new ExemptAccount();
        vault.setExempt(address(exempt), true);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        asset.mint(address(this), SEED + PAID);
        asset.approve(address(exempt), SEED);
        exempt.seed(asset, vault, SEED);
        assertEq(vault.balanceOf(address(exempt)), SEED, "exempt seed minted 1:1, no fee");
        assertEq(vault.claimableAssetFees(), 0, "seed booked no fee");

        // Non-exempt caller, non-exempt receiver: 10% haircut, and the fee is booked.
        uint256 erc4626Quote = vault.previewDeposit(PAID);
        uint256 quote = vault.previewDeposit(PAID, alice);
        assertEq(quote, 9_000 ether, "haircut quote");
        assertEq(erc4626Quote, quote, "receiver-less preview is the non-exempt quote");
        asset.approve(address(vault), PAID);
        uint256 shares = vault.deposit(PAID, alice);
        assertEq(shares, quote, "minted = preview");
        assertEq(vault.balanceOf(alice), 9_000 ether, "alice holds the shares");
        uint256 fee = vault.revBp(PAID, vault.ENTRY());
        assertEq(vault.claimableAssetFees(), fee, "fee booked for the charged deposit");
        assertGt(fee, 0, "fee ledger is not zero");

        // Exempt caller, non-exempt receiver (the report's symmetric case): still charged and booked.
        asset.mint(address(exempt), 1_000 ether);
        uint256 quoteBob = vault.previewDeposit(1_000 ether, bob);
        assertEq(quoteBob, vault.subBp(vault.convertToShares(1_000 ether), vault.ENTRY()), "bob is quoted the haircut");
        vm.prank(address(exempt));
        asset.approve(address(vault), 1_000 ether);
        vm.prank(address(exempt));
        uint256 sharesBob = vault.deposit(1_000 ether, bob);
        assertEq(sharesBob, quoteBob, "minted = preview for bob");
        assertEq(vault.claimableAssetFees(), fee + vault.revBp(1_000 ether, vault.ENTRY()), "bob's fee booked too");
        console2.log("patched: alice shares / fee booked");
        console2.log(shares);
        console2.log(fee);
    }
}
