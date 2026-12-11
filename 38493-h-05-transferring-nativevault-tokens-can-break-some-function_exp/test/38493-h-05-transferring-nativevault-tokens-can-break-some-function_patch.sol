// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NativeVault.transferShares()
// reverts with NotImplemented(), as Karak's NativeVault overrides transfer() and
// transferFrom(). Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/38493-h-05-transferring-nativevault-tokens-can-break-some-function.sol";

// Patch verification for finding 38493 (Karak NativeVault shares can be transferred away
// from the node owner, so slash charges the ETH that backs the recipient's shares).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/38493-h-05-transferring-nativevault-tokens-can-break-some-function_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding38493PatchTest is Test {
    address internal constant BUYER = 0x2222222222222222222222222222222222222222;
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched vault: the share transfer reverts, so the whole run() is
    /// rolled back and the 100 ETH stays with the caller.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        uint256 before = address(this).balance;

        vm.expectRevert(NotImplemented.selector);
        e.run{value: 100 ether}();

        assertEq(address(this).balance, before, "the 100 ETH never left");
        assertEq(address(e.vault()), address(0), "run() rolled back: no vault was kept");
        assertEq(address(e.marker()), address(0), "nothing mis-slashed");

        // The same steps by hand: the transfer fails, the owner keeps the shares,
        // and the slash charges 0 while the vault keeps its 100 ETH backing.
        NativeVault vault = new NativeVault();
        vault.deposit{value: 100 ether}(address(this));
        vm.expectRevert(NotImplemented.selector);
        vault.transferShares(BUYER, 100 ether);
        assertEq(vault.balanceOf(address(this)), 100 ether, "owner still holds the shares");
        assertEq(vault.balanceOf(BUYER), 0, "buyer got nothing");
        uint256 charged = vault.slash(address(this));
        assertEq(charged, 0, "no slash: shares still match the restake");
        assertEq(address(vault).balance, 100 ether, "backing stays");
        assertEq(vault.convertToAssets(vault.balanceOf(address(this))), 100 ether, "shares still worth 100");
    }

    /// The vault still works for honest node owners: deposits mint shares, a slash
    /// with no loss charges 0, and the share price is unchanged.
    function test_patched_depositAndSlashStillWork() public {
        NativeVault vault = new NativeVault();
        address alice = makeAddr("alice");
        vm.deal(alice, 60 ether);

        vault.deposit{value: 100 ether}(address(this));
        vm.prank(alice);
        vault.deposit{value: 60 ether}(alice);

        assertEq(vault.totalSupply(), 160 ether, "shares minted 1:1");
        assertEq(vault.totalAssets(), 160 ether, "assets booked");
        assertEq(vault.balanceOf(alice), 60 ether, "alice's shares");
        assertEq(vault.totalRestakedETH(alice), 60 ether, "alice's restake");

        assertEq(vault.slash(address(this)), 0, "owner: nothing to slash");
        vm.prank(alice);
        assertEq(vault.slash(alice), 0, "alice: nothing to slash");

        assertEq(address(vault).balance, 160 ether, "all ETH stays in the vault");
        assertEq(vault.convertToAssets(vault.balanceOf(address(this))), 100 ether, "owner's shares worth 100");
        assertEq(vault.convertToAssets(vault.balanceOf(alice)), 60 ether, "alice's shares worth 60");
    }

    receive() external payable {}
}
