// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakedCapAdapter.price
// sets capTokenDecimals to 10 ** decimals(), the fix CAP Labs shipped in commit
// c5e4518. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/61540-wrong-captokendecimals-value-used-in-stakedcapadapterprice-c.sol";

// Patch verification for finding 61540 (wrong capTokenDecimals in StakedCapAdapter.price).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61540-wrong-captokendecimals-value-used-in-stakedcapadapterprice-c_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61540PatchTest is Test {
    /// Same attack, patched adapter: price() returns 1000000, so the exploit's
    /// check that the price is 0 fails and the vault keeps its underlying.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC20Min underlying = e.underlying();
        StakedVault vault = e.vault();

        vm.expectRevert(bytes("zero price"));
        e.run();

        // The run was rolled back: the vault still holds the 10 ether and 1000 shares.
        assertEq(underlying.balanceOf(address(vault)), 10 ether, "vault keeps underlying");
        assertEq(vault.balanceOf(address(vault)), 1000 ether, "vault keeps shares");
        assertEq(underlying.balanceOf(address(this)), 0, "attacker got nothing");
        assertEq(vault.assetsOut(), 0, "no assets recorded out");
        assertEq(vault.paid(), 0, "no payment recorded");
    }

    /// The patched adapter still prices the vault, and a buy at that price records
    /// the fair 10 ether cost and transfers the 10 ether of underlying.
    function test_patched_priceAndBuyStillWork() public {
        Exploit e = new Exploit();
        StakedCapAdapter adapter = e.adapter();
        PriceOracle oracle = e.oracle();
        StakedVault vault = e.vault();
        ERC20Min underlying = e.underlying();

        (uint256 px, uint256 updated) = oracle.read(address(vault));
        assertEq(px, 1_000_000, "fair 8-decimal price");
        assertEq(updated, 1, "timestamp");
        assertEq(adapter.priceFixed(address(vault)), 1_000_000, "priceFixed unchanged");
        assertEq(vault.convertToAssets(1e18), 0.01 ether, "one share is 0.01 underlying");

        uint256 outAssets = vault.buy(address(this), px);
        assertEq(outAssets, 10 ether, "assets out");
        assertEq(vault.paid(), 10 ether, "fair cost recorded");
        assertEq(underlying.balanceOf(address(this)), 10 ether, "buyer received underlying");
        assertEq(vault.balanceOf(address(this)), 1000 ether, "buyer received shares");
        assertEq(underlying.balanceOf(address(vault)), 0, "vault paid out underlying");
    }
}
