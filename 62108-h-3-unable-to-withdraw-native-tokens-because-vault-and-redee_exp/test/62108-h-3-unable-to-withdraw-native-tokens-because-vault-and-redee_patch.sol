// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.getLiquidAssets and
// BasicRedeemHook.getLiquidAssets return the ETH balance when asset is the native
// sentinel, the same branch Mellow shipped in TransferLibrary.balanceOf (PR #10).
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/62108-h-3-unable-to-withdraw-native-tokens-because-vault-and-redee.sol";

/// @dev Minimal ERC-20 view used to show the patched vault still reads token balances.
contract MockERC20 {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }
}

// Patch verification for finding 62108 (native getLiquidAssets calls ERC20.balanceOf).
// The control (the query and withdraw revert on the original code) is the PoC's own test,
// test/62108-h-3-unable-to-withdraw-native-tokens-because-vault-and-redee_exp.sol.
//
// Run offline: forge test --offline -vv
contract Mellow62108PatchTest is Test {
    /// Same run, patched vault: getLiquidAssets succeeds, so the PoC's
    /// require(getLiquidAssetsReverted) reverts and the deposit is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vault vault = e.vault();
        vm.deal(address(e), 1 ether);

        vm.expectRevert(bytes("getLiquidAssets must revert for native"));
        e.run();

        // The run rolled back: the exploit still holds its 1 ETH, the vault is empty.
        assertEq(address(e).balance, 1 ether, "exploit ETH returned with the revert");
        assertEq(address(vault).balance, 0, "vault holds nothing after the revert");
        assertEq(vault.ethDeposited(), 0, "no deposit booked");

        // The same vault can now answer the native liquid-asset query.
        assertEq(vault.getLiquidAssets(), 0, "native query succeeds");
        vm.deal(address(vault), 1 ether);
        assertEq(vault.getLiquidAssets(), 1 ether, "native query returns vault ETH");
        assertEq(address(vault).balance, 1 ether, "1 ETH is not stuck behind a reverting query");
    }

    /// Native deposit, liquid query (no hook and with the hook) and withdraw still work.
    /// An ERC-20 vault still reports IERC20.balanceOf.
    function test_patched_nativeWithdrawAndHookStillWork() public {
        Vault vault = new Vault(NATIVE);
        BasicRedeemHook hook = new BasicRedeemHook();

        vault.depositNative{value: 1 ether}();
        assertEq(address(vault).balance, 1 ether, "deposited");
        assertEq(vault.getLiquidAssets(), 1 ether, "no-hook native liquid assets");

        vault.setHook(address(hook));
        assertEq(vault.getLiquidAssets(), 1 ether, "hook native liquid assets");
        vm.prank(address(vault));
        assertEq(hook.getLiquidAssets(NATIVE), 1 ether, "hook reads vault ETH");

        uint256 before = address(this).balance;
        assertTrue(vault.processWithdraw(address(this), 1 ether), "withdraw");
        assertEq(address(vault).balance, 0, "vault paid out");
        assertEq(vault.ethDeposited(), 0, "deposit cleared");
        assertEq(address(this).balance, before + 1 ether, "receiver got 1 ETH");

        MockERC20 token = new MockERC20();
        Vault erc20Vault = new Vault(address(token));
        token.mint(address(erc20Vault), 5 ether);
        assertEq(erc20Vault.getLiquidAssets(), 5 ether, "ERC-20 path still uses balanceOf");
        erc20Vault.setHook(address(hook));
        assertEq(erc20Vault.getLiquidAssets(), 5 ether, "hook ERC-20 path still uses balanceOf");
    }

    receive() external payable {}
}
