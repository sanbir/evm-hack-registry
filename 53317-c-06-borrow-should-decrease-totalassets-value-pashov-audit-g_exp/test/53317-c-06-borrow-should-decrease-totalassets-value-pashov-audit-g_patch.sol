// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OmoVault.borrow
// subtracts the borrowed amount from totalAssets before the transfer, the
// accounting Pashov C-06 recommended. Everything else is byte-for-byte the
// vulnerable file, including OmoVaultFixed, the Exploit and the attack it runs.
import "../patch/src/test/53317-c-06-borrow-should-decrease-totalassets-value-pashov-audit-g.sol";

// Patch verification for finding 53317 (borrow leaves totalAssets inflated).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53317-c-06-borrow-should-decrease-totalassets-value-pashov-audit-g_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53317PatchTest is Test {
    /// Same attack, patched vault: borrow drops totalAssets by 50, so the later
    /// depositor is not shorted. The PoC's own inflation check then reverts and
    /// the run is rolled back, so the caller is paid nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken asset = e.asset();
        Bob bob = e.bob();
        OmoVault vault = e.vault();

        vm.expectRevert(bytes("totalAssets not inflated by the borrow"));
        e.run();

        assertEq(asset.balanceOf(address(this)), 0, "attacker got nothing");
        assertEq(e.bobGot(), 0, "run rolled back");
        assertEq(e.bobLoss(), 0, "no loss recorded");
        assertEq(asset.balanceOf(address(bob)), 0, "bob holds nothing after the revert");
        assertEq(vault.totalAssets(), 0, "vault total rolled back");
        assertEq(asset.balanceOf(address(vault)), 0, "vault cash rolled back");
    }

    /// The patched vault still serves honest users: after the agent borrows,
    /// totalAssets matches cash, the later depositor is minted the fair share
    /// count, and both depositors withdraw what the cash can pay.
    function test_patched_borrowThenLaterDepositPaysInFull() public {
        MiniToken asset = new MiniToken("OUSD");
        Sink sink = new Sink();
        OmoVault vault = new OmoVault(address(asset), address(this));
        Bob bob = new Bob(address(asset));

        asset.mint(address(this), 100 ether);
        asset.approve(address(vault), 100 ether);
        vault.deposit(100 ether);
        vault.borrow(50 ether, address(sink));
        assertEq(vault.totalAssets(), 50 ether, "totalAssets dropped by the borrow");
        assertEq(vault.totalAssets(), asset.balanceOf(address(vault)), "totalAssets matches cash");
        assertEq(asset.balanceOf(address(sink)), 50 ether, "agent received 50");

        asset.mint(address(bob), 100 ether);
        bob.deposit(IVault(address(vault)), 100 ether);
        assertEq(vault.sharesOf(address(bob)), 200 ether, "later depositor minted 200 shares");

        uint256 aliceGot = vault.withdraw(vault.sharesOf(address(this)));
        uint256 bobGot = bob.withdrawAll(IVault(address(vault)));

        assertEq(aliceGot, 50 ether, "first depositor fair claim");
        assertEq(bobGot, 100 ether, "later depositor paid in full");
        assertEq(asset.balanceOf(address(bob)), 100 ether, "bob whole");
        assertEq(vault.totalAssets(), 0, "vault emptied");
        assertEq(asset.balanceOf(address(vault)), 0, "no cash left");
    }
}
