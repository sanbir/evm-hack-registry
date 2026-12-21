// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): utilizationData is
// keyed by vault and asset, as CAP Labs shipped in PR #100. accrue reads the
// vault configured for that asset. The Exploit getter is updated only so the
// nested mapping still compiles; run() still calls rate(evil) then accrue.
import "../patch/src/test/61535-unvalidated-vault-address-in-vaultadapter-allows-interest-r.sol";

// Patch verification for finding 61535 (unvalidated vault address in VaultAdapter.rate).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61535-unvalidated-vault-address-in-vaultadapter-allows-interest-r_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61535PatchTest is Test {
    address internal constant ASSET = address(0xA55E7);

    /// Same attack, patched adapter: rate(evil) writes only the evil vault's slot.
    /// accrue reads the configured vault (unset), charges 0, and run() reverts
    /// on its own "charged" check. The 6000 collateral stays in the adapter.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Coll coll = e.coll();
        VaultAdapter adapter = e.adapter();

        vm.expectRevert(bytes("charged"));
        e.run();

        assertEq(coll.balanceOf(address(e)), 0, "lender received nothing");
        assertEq(coll.balanceOf(address(adapter)), 6_000 ether, "borrower collateral intact");
        assertEq(adapter.charged(), 0, "no interest charged");
        (uint256 honestIndex,, uint256 honestMult) = adapter.utilizationData(address(0), ASSET);
        assertEq(honestIndex, 0, "configured slot untouched");
        assertEq(honestMult, 0, "configured multiplier untouched");
    }

    /// Honest vault still prices and charges: 0.1 utilization on 1000 principal
    /// seizes 100 and leaves 5900. A later evil rate() cannot overwrite that slot.
    function test_patched_honestVaultStillCharges100() public {
        Coll coll = new Coll();
        VaultAdapter adapter = new VaultAdapter(coll);
        HonestVault honest = new HonestVault();
        EvilVault evil = new EvilVault();
        coll.mint(address(adapter), 6_000 ether);

        adapter.setVault(ASSET, address(honest));
        uint256 quote = adapter.rate(address(honest), ASSET);
        adapter.rate(address(evil), ASSET);
        uint256 charged = adapter.accrue(ASSET, address(this));

        assertEq(quote, 0.1 ether, "honest util");
        assertEq(charged, 100 ether, "interest");
        assertEq(coll.balanceOf(address(adapter)), 5_900 ether, "borrower keeps 5900");
        assertEq(coll.balanceOf(address(this)), 100 ether, "lender received 100");
        (uint256 evilIndex,, uint256 evilMult) = adapter.utilizationData(address(evil), ASSET);
        assertEq(evilIndex, 9 ether, "evil slot is isolated");
        assertEq(evilMult, 5 ether, "evil util stays in its own slot");
        (uint256 honestIndex,, uint256 honestMult) = adapter.utilizationData(address(honest), ASSET);
        assertEq(honestIndex, 1 ether, "honest index kept");
        assertEq(honestMult, 0.1 ether, "honest util kept");
    }
}
