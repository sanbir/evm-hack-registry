// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ValuePool.addValue
// credits only the shares the ERC4626 vault minted, so a 1% deposit fee is not
// booked as full value. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/56950-h-1-incorrect-handling-of-erc4626-vaults-with-fees-sherlock.sol";

// Patch verification for finding 56950 (ValuePool.addValue credits full value
// after a fee-taking ERC4626 deposit).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/56950-h-1-incorrect-handling-of-erc4626-vaults-with-fees-sherlock_exp.sol.
//
// Run offline: forge test --offline -vv
contract FeeVaultHandlingPatchTest is Test {
    /// Same attack, patched pool: Alice is credited 99e18, the run's
    /// require(valueOf == 100e18) reverts, and residual inventory is untouched.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("alice credit"));
        e.run();

        // run() rolled back to the constructor: nothing seeded, nothing stolen.
        assertEq(e.stolenFromResidual(), 0, "no residual theft booked");
        assertEq(e.pool().vaultAssets(), 0, "vault empty after revert");
        assertEq(e.pool().totalValue(), 0, "no value booked after revert");
        assertEq(e.token().balanceOf(address(e.alice())), 0, "alice holds nothing");

        // Replay the finding path on a fresh patched pool: deposit 100, credit 99,
        // residual stays solvent.
        MockERC20 token = new MockERC20();
        FeeVault vault = new FeeVault(token);
        ValuePool pool = new ValuePool(token, vault);
        token.mint(address(this), 1000 ether);
        token.approve(address(pool), 1000 ether);
        pool.seed(1000 ether);

        Depositor alice = new Depositor(pool);
        token.mint(address(alice), 100 ether);
        alice.deposit(100 ether);
        assertEq(pool.valueOf(address(alice)), 99 ether, "alice credited net shares");
        assertEq(pool.vaultShares(), 1099 ether, "99 shares minted");
        assertEq(pool.vaultAssets(), 1099 ether, "assets match shares");
        assertEq(pool.totalValue(), 1099 ether, "booked value matches assets");

        alice.withdraw(99 ether);
        assertEq(token.balanceOf(address(alice)), 99 ether, "alice withdraws net");
        assertEq(pool.vaultAssets(), 1000 ether, "residual inventory intact");
        assertEq(pool.valueOf(address(this)), 1000 ether, "seed still credited 1000");
        assertEq(pool.totalValue(), 1000 ether, "pool solvent after alice exit");
        pool.removeValue(1000 ether);
        assertEq(token.balanceOf(address(this)), 1000 ether, "seed can fully exit");
    }

    /// Honest users can still seed, deposit through the fee vault, and withdraw
    /// the value they were credited. The fee is paid by the depositor.
    function test_patched_depositCreditsNetAndWithdraws() public {
        MockERC20 token = new MockERC20();
        FeeVault vault = new FeeVault(token);
        ValuePool pool = new ValuePool(token, vault);

        token.mint(address(this), 1000 ether);
        token.approve(address(pool), 1000 ether);
        pool.seed(1000 ether);
        assertEq(pool.totalValue(), 1000 ether, "seed value");
        assertEq(pool.vaultAssets(), 1000 ether, "seed assets");
        assertEq(pool.vaultShares(), 1000 ether, "seed shares");

        Depositor bob = new Depositor(pool);
        token.mint(address(bob), 100 ether);
        bob.deposit(100 ether);
        assertEq(pool.valueOf(address(bob)), 99 ether, "bob credited minted shares");
        assertEq(pool.vaultAssets(), pool.totalValue(), "assets cover booked value");

        uint256 before = token.balanceOf(address(bob));
        bob.withdraw(99 ether);
        assertEq(token.balanceOf(address(bob)) - before, 99 ether, "bob withdraws 99");
        assertEq(pool.valueOf(address(bob)), 0, "bob fully exited");
        assertEq(pool.vaultAssets(), 1000 ether, "seed inventory unchanged");
        assertEq(pool.totalValue(), 1000 ether, "seed value unchanged");

        pool.removeValue(400 ether);
        assertEq(token.balanceOf(address(this)), 400 ether, "partial seed withdraw");
        assertEq(pool.vaultAssets(), 600 ether, "remaining assets");
        assertEq(pool.totalValue(), 600 ether, "remaining value");
    }
}
