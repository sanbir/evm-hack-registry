// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault._release writes
// data.length into memory and copies the bytes from data.offset, the change Solady
// shipped in PR 1237. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/45409-unsound-assumption-about-structure-of-calldata-arrays-spearb.sol";

// Patch verification for finding 45409 (unsound assumption about calldata arrays).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45409-unsound-assumption-about-structure-of-calldata-arrays-spearb_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45409PatchTest is Test {
    /// Same attack, patched Vault: the encoded length is the slice's own length (32),
    /// not the 1000 ether amount in the word before it, so run()'s
    /// require(taken == 1000 ether) fails and nothing leaves the vault.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        PayToken token = exploit.token();
        Vault vault = exploit.vault();
        assertEq(token.balanceOf(address(vault)), 1000 ether, "setup: vault funded");

        vm.expectRevert(bytes("taken"));
        exploit.run();

        assertEq(token.balanceOf(address(vault)), 1000 ether, "vault keeps 1000");
        assertEq(token.balanceOf(address(exploit)), 0, "attacker got nothing");
        assertEq(exploit.taken(), 0, "nothing recorded as taken");
    }

    /// The same crafted claim, called directly (no require in the way): the vault
    /// re-encodes the slice correctly, so the length word is 32 and the recipient is
    /// the address argument. The amount argument no longer reaches the transfer.
    function test_patched_amountArgumentIsIgnored() public {
        PayToken token = new PayToken();
        Vault vault = new Vault(token);
        token.mint(address(vault), 1000 ether);
        address alice = makeAddr("alice");

        uint256 paid = vault.claim(1000 ether, alice);

        assertEq(paid, 32, "paid = slice length");
        assertEq(token.balanceOf(alice), 32, "alice received 32 wei");
        assertEq(token.balanceOf(address(vault)), 1000 ether - 32, "vault keeps the rest");
    }

    /// The copy still works for any amount argument: the recipient is decoded from the
    /// slice and the encoded length is always data.length.
    function test_patched_recipientDecodedForAnyAmount() public {
        PayToken token = new PayToken();
        Vault vault = new Vault(token);
        token.mint(address(vault), 1000 ether);
        address bob = makeAddr("bob");

        assertEq(vault.claim(0, bob), 32, "amount 0");
        assertEq(vault.claim(32, bob), 32, "amount 32");
        assertEq(vault.claim(type(uint256).max, bob), 32, "amount max");
        assertEq(token.balanceOf(bob), 96, "bob received 3 x 32 wei");
        assertEq(token.balanceOf(address(vault)), 1000 ether - 96, "vault paid only 96 wei");
    }
}
