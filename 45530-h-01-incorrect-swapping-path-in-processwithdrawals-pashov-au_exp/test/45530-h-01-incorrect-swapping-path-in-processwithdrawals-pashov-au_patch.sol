// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GammaVault.processWithdrawals
// sells the base token along `isAssetToken0 ? path1 : path0` instead of always `path1`,
// as the Pashov recommendation asks. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/45530-h-01-incorrect-swapping-path-in-processwithdrawals-pashov-au.sol";

// Patch verification for finding 45530 (GammaVault.processWithdrawals always swaps along path1).
// The control (the wrong-way swap happens on the original code) is the PoC's own test,
// test/45530-h-01-incorrect-swapping-path-in-processwithdrawals-pashov-au_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45530PatchTest is Test {
    address internal constant WITHDRAW_VAULT = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched vault: the base USDC is sold along path0 (USDC -> WETH), so the
    /// withdraw vault receives 200 WETH and the exploit's check that it got 0 reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken usdc = e.usdc();
        MockToken weth = e.weth();
        GammaVault vault = e.vault();
        Router router = e.router();

        vm.expectRevert(bytes("withdraw vault got WETH"));
        e.run();

        // Rolled back: the router did not take the vault's WETH.
        assertEq(weth.balanceOf(address(router)), 200e18, "router keeps its 200 WETH, takes none");
        assertEq(weth.balanceOf(address(vault)), 100e18, "vault WETH untouched");
        assertEq(usdc.balanceOf(address(vault)), 100e18, "vault USDC untouched");

        // The same call on the same state, outside the exploit's checks: the withdraw
        // vault is paid the full 200 WETH (100 held + 100 bought with the 100 USDC).
        vault.processWithdrawals(abi.encode(address(usdc), address(weth)), abi.encode(address(weth), address(usdc)));
        assertEq(weth.balanceOf(WITHDRAW_VAULT), 200e18, "withdraw vault gets 200 WETH");
        assertEq(weth.balanceOf(address(vault)), 0, "all WETH forwarded");
        assertEq(usdc.balanceOf(address(vault)), 0, "all base USDC sold");
        assertEq(weth.balanceOf(address(router)), 100e18, "router paid out 100 WETH for 100 USDC");
        assertEq(usdc.balanceOf(address(router)), 300e18, "router received the 100 USDC");
        console2.log("patched: withdraw vault WETH");
        console2.log(weth.balanceOf(WITHDRAW_VAULT));
    }

    /// Asset token is token0 (the Arbitrum/Base WETH/USDC ordering): the base token is
    /// token1 and the patched vault still sells it along path1, as the original code did.
    function test_patched_assetToken0StillSellsAlongPath1() public {
        MockToken weth = new MockToken("WETH"); // token0
        MockToken usdc = new MockToken("USDC"); // token1
        Router router = new Router();
        GammaVault vault = new GammaVault(weth, usdc, router, WITHDRAW_VAULT);
        // The model's constructor hardcodes assetToken = token1, isAssetToken0 = false.
        // Switch to assetToken = token0 (slot 2) and isAssetToken0 = true (slot 4, byte 20,
        // packed after withdrawVault).
        vm.store(address(vault), bytes32(uint256(2)), bytes32(uint256(uint160(address(weth)))));
        vm.store(
            address(vault), bytes32(uint256(4)), bytes32((uint256(1) << 160) | uint256(uint160(WITHDRAW_VAULT)))
        );
        assertTrue(vault.isAssetToken0(), "asset is token0");
        assertEq(address(vault.assetToken()), address(weth), "asset is WETH");
        assertEq(vault.withdrawVault(), WITHDRAW_VAULT, "withdraw vault preserved");

        weth.mint(address(vault), 100e18);
        usdc.mint(address(vault), 100e18);
        weth.mint(address(router), 200e18);
        usdc.mint(address(router), 200e18);

        // path0 = token0 -> token1 (WETH -> USDC), path1 = token1 -> token0 (USDC -> WETH).
        vault.processWithdrawals(abi.encode(address(weth), address(usdc)), abi.encode(address(usdc), address(weth)));
        assertEq(weth.balanceOf(WITHDRAW_VAULT), 200e18, "withdraw vault gets 200 WETH");
        assertEq(usdc.balanceOf(address(vault)), 0, "base USDC sold");
        assertEq(weth.balanceOf(address(router)), 100e18, "router sold 100 WETH for the USDC");
    }

    /// Asset token is token1 (the Ethereum ordering) with a different base amount: the
    /// withdraw vault gets the held asset plus exactly what the base balance buys.
    function test_patched_assetToken1PaysWithdrawVault() public {
        MockToken usdc = new MockToken("USDC"); // token0
        MockToken weth = new MockToken("WETH"); // token1
        Router router = new Router();
        GammaVault vault = new GammaVault(usdc, weth, router, WITHDRAW_VAULT);
        usdc.mint(address(vault), 30e18);
        weth.mint(address(vault), 5e18);
        weth.mint(address(router), 100e18);

        vault.processWithdrawals(abi.encode(address(usdc), address(weth)), abi.encode(address(weth), address(usdc)));
        assertEq(weth.balanceOf(WITHDRAW_VAULT), 35e18, "5 held + 30 bought");
        assertEq(usdc.balanceOf(address(router)), 30e18, "router got the base USDC");
        assertEq(usdc.balanceOf(address(vault)), 0, "no base left");

        // No base balance: nothing is swapped and nothing more is sent.
        weth.mint(address(vault), 7e18);
        vault.processWithdrawals(abi.encode(address(usdc), address(weth)), abi.encode(address(weth), address(usdc)));
        assertEq(weth.balanceOf(WITHDRAW_VAULT), 35e18, "unchanged without a base balance");
    }
}
