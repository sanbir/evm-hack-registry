// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultETH.SellETH is
// nonReentrant and clears the caller's shares before it sends WETH to the risk
// manager, as Zokyo recommended. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/37229-reentrancy-attack-is-possible-on-selleth-function-zokyo-none.sol";

/// A risk manager that accepts WETH and does nothing in its hook.
contract PatchHonestRiskManager {
    function onETH(uint256) external {}
}

/// A risk manager that tries to reenter SellETH from its hook but swallows the revert,
/// so the outer sale can complete. Shows what the reentered call would see.
contract PatchCatchingRiskManager {
    VaultETH public vault;
    bool public reentryFailed;

    function setVault(VaultETH vault_) external {
        vault = vault_;
    }

    function onETH(uint256) external {
        try vault.SellETH(1 ether) {} catch {
            reentryFailed = true;
        }
    }

    function sell() external {
        vault.SellETH(1 ether);
    }
}

// Patch verification for finding 37229 (reentrancy in VaultETH.SellETH).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/37229-reentrancy-attack-is-possible-on-selleth-function-zokyo-none_exp.sol.
//
// Run offline: forge test --offline -vv
contract SellEthReentrancyPatchTest is Test {
    /// Same attack, patched vault: the reentered SellETH reverts on the lock, which
    /// unwinds the WETH transfer and the outer sale. The victim's WETH stays.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        WETH weth = e.weth();
        VaultETH vault = e.vault();
        assertEq(weth.balanceOf(address(vault)), 2 ether, "setup: vault holds 2 WETH");

        vm.expectRevert(bytes("ReentrancyGuard: reentrant call"));
        e.run();

        assertEq(weth.balanceOf(address(vault)), 2 ether, "vault keeps 2 WETH");
        assertEq(weth.balanceOf(address(e)), 0, "risk manager got nothing");
        assertEq(vault.shares(e.victim()), 1 ether, "victim shares still 1");
        assertEq(vault.shares(address(e)), 1 ether, "caller shares unchanged (sale rolled back)");
        assertEq(vault.sold(), 0, "nothing sold");
    }

    /// Honest sales still work: two sellers in turn each pay the risk manager exactly
    /// their share, the sold counter adds up, and the lock is released between calls.
    function test_patched_honestSellsPayRiskManager() public {
        WETH weth = new WETH();
        PatchHonestRiskManager rm = new PatchHonestRiskManager();
        VaultETH vault = new VaultETH(weth, address(rm));
        address seller = address(0xBEEF);
        address other = address(0xCAFE);
        weth.mint(address(vault), 2 ether);
        vault.credit(seller, 1 ether);
        vault.credit(other, 1 ether);

        vm.prank(seller);
        vault.SellETH(1 ether);
        assertEq(weth.balanceOf(address(rm)), 1 ether, "risk manager paid 1 WETH");
        assertEq(weth.balanceOf(address(vault)), 1 ether, "other seller's WETH stays");
        assertEq(vault.shares(seller), 0, "seller shares cleared");
        assertEq(vault.shares(other), 1 ether, "other shares untouched");

        vm.prank(other);
        vault.SellETH(1 ether);
        assertEq(weth.balanceOf(address(rm)), 2 ether, "second sale paid");
        assertEq(weth.balanceOf(address(vault)), 0, "vault fully sold");
        assertEq(vault.sold(), 2 ether, "sold counts both sales");
    }

    /// A risk manager that swallows the reentry revert still receives only the caller's
    /// share: the reentered call fails and the victim's WETH stays in the vault.
    function test_patched_caughtReentryPaysOnlyOnce() public {
        WETH weth = new WETH();
        PatchCatchingRiskManager rm = new PatchCatchingRiskManager();
        VaultETH vault = new VaultETH(weth, address(rm));
        rm.setVault(vault);
        weth.mint(address(vault), 2 ether);
        vault.credit(address(0xCAFE), 1 ether);
        vault.credit(address(rm), 1 ether);

        rm.sell();
        assertTrue(rm.reentryFailed(), "reentered SellETH reverted");
        assertEq(weth.balanceOf(address(rm)), 1 ether, "only the caller's share");
        assertEq(weth.balanceOf(address(vault)), 1 ether, "victim WETH stays");
        assertEq(vault.shares(address(0xCAFE)), 1 ether, "victim shares");
        assertEq(vault.shares(address(rm)), 0, "caller shares cleared");
        assertEq(vault.sold(), 1 ether, "one sale recorded");
    }
}
