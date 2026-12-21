// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AdapterVault
// ignores caller pregen_info and always computes mint and spot quotes.
// Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/55659-h-01-malicious-proposer-can-use-pregen-info-to-drain-vault-a.sol";

// Patch verification for finding 55659 (proposer pregen_info forces a pool buy).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/55659-h-01-malicious-proposer-can-use-pregen-info-to-drain-vault-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55659PatchTest is Test {
    /// Same attack, patched vault: lying pregen is ignored, the vault mints
    /// 5000 PT, and the PoC's harm assertion reverts. The vault keeps its
    /// 5000 asset until the reverted call, and the pool is not drained.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        AdapterVault vault = exploit.vault();
        Pool pool = exploit.pool();
        Erc20 asset = exploit.asset();
        Erc20 pt = exploit.pt();

        vm.expectRevert(bytes("vault bought few PT"));
        exploit.run();

        assertEq(asset.balanceOf(address(exploit)), 5000, "proposer keeps seed");
        assertEq(asset.balanceOf(address(vault)), 5000, "vault keeps its asset");
        assertEq(pt.balanceOf(address(vault)), 0, "vault minted nothing after revert");
        assertEq(pool.ptReserve(), 10000, "pool PT reserve unchanged");
        assertEq(pool.assetReserve(), 10000, "pool asset reserve unchanged");
        emit log_named_uint("proposer asset after reverted run", asset.balanceOf(address(exploit)));
        emit log_named_uint("vault asset after reverted run", asset.balanceOf(address(vault)));
    }

    /// Lying pregen no longer forces a swap: after the same front-run the
    /// vault quotes 1667 against a mint of 5000 and mints.
    function test_patched_lyingPregenMintsInsteadOfSwapping() public {
        Erc20 pt = new Erc20("Principal", "PT");
        Erc20 asset = new Erc20("Asset", "ASSET");
        Pool pool = new Pool(pt, asset);
        AdapterVault vault = new AdapterVault(asset, pt, pool, true);

        asset.mint(address(this), 5000);
        asset.approve(address(pool), 5000);
        uint256 bought = pool.swapAssetForPt(5000);
        assertEq(bought, 3334, "front run");
        assertEq(pool.quoteAssetToPt(5000), 1667, "moved spot quote");

        bytes memory lie = abi.encode(uint256(0), uint256(1));
        uint256 vaultPt = vault.balanceAdapters(5000, lie);
        assertEq(vaultPt, 5000, "mint wins on computed quotes");
        assertEq(pt.balanceOf(address(vault)), 5000, "vault holds minted PT");
        assertEq(asset.balanceOf(address(vault)), 5000, "mint path does not pull extra asset");
        assertEq(pool.ptReserve(), 6666, "pool PT untouched by the vault");
        assertEq(pool.assetReserve(), 15000, "pool asset untouched by the vault");
        emit log_named_uint("vault PT after lying pregen", vaultPt);
    }

    /// Honest rebalance still swaps when the pool quote beats minting 1:1.
    function test_patched_swapsWhenSpotBeatsMint() public {
        Erc20 pt = new Erc20("Principal", "PT");
        Erc20 asset = new Erc20("Asset", "ASSET");
        Pool pool = new Pool(pt, asset);
        AdapterVault vault = new AdapterVault(asset, pt, pool, true);

        pt.mint(address(this), 5000);
        pt.approve(address(pool), 5000);
        pool.swapPtForAsset(5000);

        uint256 spot = pool.quoteAssetToPt(5000);
        assertGt(spot, 5000, "spot beats mint");

        uint256 vaultPt = vault.balanceAdapters(5000, "");
        assertEq(vaultPt, spot, "vault took the better pool quote");
        assertEq(pt.balanceOf(address(vault)), spot, "vault holds swapped PT");
        assertEq(asset.balanceOf(address(vault)), 0, "vault spent 5000 asset");
        emit log_named_uint("vault PT after honest swap", vaultPt);
    }
}
