// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.increaseBalance
// mints the full share amount for the deposit (`shares += amount`) instead of half of it.
// In the real NativeVault._increaseBalance the halving comes from adding the deposit to
// totalAssets before convertToShares; Karak's fix converts first and adds afterwards.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/38492-karak-increase-balance-shares.sol";

// Patch verification for finding 38492 (Pashov H-04, Karak NativeVault._increaseBalance
// mints fewer shares than expected).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/38492-karak-increase-balance-shares_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding38492PatchTest is Test {
    /// Same attack, patched contract: a 100-unit balance increase mints 100 shares, not 50,
    /// so the exploit's check for the halved amount fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable v = e.bug();
        assertEq(v.shares(), 0, "no shares before");

        e.attack();

        assertEq(v.shares(), 100, "full 100 shares minted for 100 assets");
        assertFalse(e.success(), "shares are not left at the halved 50");
        console2.log("patched: shares minted for a 100-unit increase =", v.shares());
    }

    /// The patched increaseBalance still serves honest node owners: every increase mints
    /// shares equal to the assets added, so equal increases get equal shares no matter
    /// how much is already in the vault (the report's 32 ETH + 32 ETH case gives 64, not 48).
    function test_patched_equalIncreasesGetEqualShares() public {
        Vulnerable v = new Vulnerable();

        v.increaseBalance(32 ether);
        assertEq(v.shares(), 32 ether, "first 32 ETH -> 32e18 shares");
        v.increaseBalance(32 ether);
        assertEq(v.shares(), 64 ether, "second 32 ETH -> another 32e18 shares, not 16e18");
        v.increaseBalance(1);
        assertEq(v.shares(), 64 ether + 1, "1 wei is not rounded away");
        v.increaseBalance(0);
        assertEq(v.shares(), 64 ether + 1, "zero increase mints nothing");
    }
}
