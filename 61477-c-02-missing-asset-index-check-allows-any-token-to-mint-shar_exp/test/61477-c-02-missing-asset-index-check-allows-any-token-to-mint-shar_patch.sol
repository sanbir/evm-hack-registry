// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): deposit() binds
// index 0 to the registered USDC token, the check Blueberry shipped in
// commit 6e0b7ac (assetDetails[index].evmContract == asset). Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack.
import "../patch/src/test/61477-c-02-missing-asset-index-check-allows-any-token-to-mint-shar.sol";

// Patch verification for finding 61477 (missing asset index check in HyperVaultRouter.deposit).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61477-c-02-missing-asset-index-check-allows-any-token-to-mint-shar_exp.sol.
//
// Run offline: forge test --offline -vv
contract Blueberry61477PatchTest is Test {
    /// Same attack, patched router: junk deposit reverts, so no shares are minted
    /// and no USDC leaves the vault.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 usdc = e.usdc();
        ShareToken share = e.shareToken();
        HyperVaultRouter router = e.router();

        vm.expectRevert(bytes("INVALID_EVM_ADDRESS"));
        e.run();

        assertEq(usdc.balanceOf(address(router)), 0, "router holds no USDC");
        assertEq(usdc.balanceOf(address(e)), 0, "exploit holds no USDC");
        assertEq(share.totalSupply(), 0, "no shares minted");
        assertEq(e.bobUsdcStolen(), 0, "nothing stolen");
        assertEq(router.tvl(), 0, "tvl unchanged");
    }

    /// Honest USDC deposits still mint shares, a registered non-USDC asset still
    /// deposits, redeem still pays USDC, and an unregistered token is rejected.
    function test_patched_usdcDepositAndRedeemStillWork() public {
        MockERC20 usdc = new MockERC20("USDC", "USDC", 8);
        ShareToken share = new ShareToken();
        HyperVaultRouter router = new HyperVaultRouter(usdc, share);

        usdc.mint(address(this), 10e8);
        usdc.approve(address(router), 10e8);
        router.deposit(address(usdc), 10e8);
        assertEq(share.balanceOf(address(this)), 10e18, "USDC deposit mints shares");
        assertEq(router.tvl(), 10e18, "tvl after USDC deposit");

        uint256 assetsOut = router.redeem(10e18);
        assertEq(assetsOut, 10e18, "redeem returns the deposited share units");
        assertEq(usdc.balanceOf(address(this)), 10e8, "redeem pays the USDC back");
        assertEq(share.totalSupply(), 0, "shares burned");

        usdc.approve(address(router), 10e8);
        router.deposit(address(usdc), 10e8);

        MockERC20 listed = new MockERC20("LIST", "LIST", 8);
        router.addAsset(address(listed), 1);
        listed.mint(address(this), 5e8);
        listed.approve(address(router), 5e8);
        router.deposit(address(listed), 5e8);
        assertEq(share.balanceOf(address(this)), 15e18, "registered asset still deposits");

        MockERC20 junk = new MockERC20("Random", "RND", 8);
        junk.mint(address(this), 1e8);
        junk.approve(address(router), 1e8);
        vm.expectRevert(bytes("INVALID_EVM_ADDRESS"));
        router.deposit(address(junk), 1e8);
        assertEq(share.totalSupply(), 15e18, "junk deposit mints nothing");
        assertEq(usdc.balanceOf(address(router)), 10e8, "router still holds the USDC");
    }
}
