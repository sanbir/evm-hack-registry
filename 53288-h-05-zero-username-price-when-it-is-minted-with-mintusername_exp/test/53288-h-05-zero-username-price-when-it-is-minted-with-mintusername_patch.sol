// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// GigaNameNFT.mintUsername refuses a zero name-table price and charges
// getMintPrice(), matching the deployed contract. setMintPrice writes that
// table. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/53288-h-05-zero-username-price-when-it-is-minted-with-mintusername.sol";

// Patch verification for finding 53288 (zero username price via mintUsername).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53288-h-05-zero-username-price-when-it-is-minted-with-mintusername_exp.sol.
//
// Run offline: cd 53288-h-05-zero-username-price-when-it-is-minted-with-mintusername_exp && forge test --offline -vv
contract Finding53288PatchTest is Test {
    uint256 internal constant NAME_PRICE = 0.005 ether;

    /// Same Exploit, patched GigaNameNFT: mintUsername reverts because the
    /// name-table price is still 0, so alice is not minted and no fee is skipped.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        GigaNameNFT names = e.names();
        AccountSystem system = e.accountSystem();

        assertEq(system.mintPrice(), NAME_PRICE, "listed price is not 0.005 ETH");
        assertEq(names.getMintPrice(), 0, "name-table price should still be unset");
        assertEq(names.balanceOf(address(this)), 0, "attacker starts with a name");

        vm.expectRevert(bytes("Mint price not set"));
        e.run();

        assertEq(names.nextId(), 0, "a token was minted");
        assertEq(names.balanceOf(address(this)), 0, "attacker received a name");
        assertEq(names.ownerOf(1), address(0), "alice was assigned");
        assertEq(names.idOfName(keccak256(bytes("alice"))), 0, "alice id recorded");
        assertEq(address(names).balance, 0, "NFT contract kept ETH");
        assertEq(address(system).balance, 0, "AccountSystem kept ETH");
        assertEq(system.feesCollected(), 0, "fees collected");
        assertEq(e.listedPrice(), 0, "run() completed far enough to record listedPrice");
    }

    /// After the name-table price is set, mintUsername charges it, rejects a
    /// zero-value call, and mintWithEth still charges the AccountSystem price.
    function test_patched_mintUsernameChargesSetPrice() public {
        Exploit e = new Exploit();
        GigaNameNFT names = e.names();
        AccountSystem system = e.accountSystem();

        names.setMintPrice(NAME_PRICE);
        assertEq(names.getMintPrice(), NAME_PRICE, "name-table price");

        vm.deal(address(this), 1 ether);

        vm.expectRevert(bytes("Insufficient payment"));
        names.mintUsername{value: 0}(address(this), "carol");
        assertEq(names.balanceOf(address(this)), 0, "zero-value mint created a name");

        names.mintUsername{value: NAME_PRICE}(address(this), "bob");
        assertEq(names.ownerOf(1), address(this), "payer did not receive bob");
        assertEq(names.tokenName(1), "bob", "minted name");
        assertEq(names.ethPaid(1), NAME_PRICE, "bob was not charged N");
        assertEq(names.balanceOf(address(this)), 1, "name balance");
        assertEq(address(names).balance, NAME_PRICE, "ETH not collected on the NFT");

        uint256 id = system.mintWithEth{value: NAME_PRICE}(address(this), "dave");
        assertEq(names.ownerOf(id), address(this), "mintWithEth payer");
        assertEq(names.tokenName(id), "dave", "mintWithEth name");
        assertEq(system.feesCollected(), NAME_PRICE, "mintWithEth fees");
        assertEq(names.balanceOf(address(this)), 2, "two names");
    }
}
