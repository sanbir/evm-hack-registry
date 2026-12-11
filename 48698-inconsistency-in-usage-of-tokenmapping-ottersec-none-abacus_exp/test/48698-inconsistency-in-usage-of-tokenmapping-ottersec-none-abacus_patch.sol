// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.remove clears the
// same key includeNft and getHeldTokenExistence use (id << 160 | nft), and clears it
// after Factory.updateNftInUse has checked existence, as OtterSec recommended.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import {Exploit, Token, Vault, Factory, Lend} from
    "../patch/src/test/48698-inconsistency-in-usage-of-tokenmapping-ottersec-none-abacus.sol";

// Patch verification for finding 48698 (inconsistent tokenMapping key in Vault.remove).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/48698-inconsistency-in-usage-of-tokenmapping-ottersec-none-abacus_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding48698PatchTest is Test {
    address constant SINK = 0x000000000000000000000000000000000000D00d;
    address constant NFT = address(0xA11C);

    /// Same attack, patched Vault: the first remove clears the real slot, so the
    /// exploit's own check that the slot is still set fails and the whole run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("slot still true"));
        e.run();

        // Nothing happened: the pool is open, no removal is counted, no loan was taken.
        assertFalse(e.vault().closed(), "pool stays open");
        assertEq(e.factory().nftRemoved(), 0, "no removal counted");
        assertEq(e.lend().debt(e.NFT(), e.ID()), 0, "no debt booked");
        assertEq(e.token().balanceOf(SINK), 0, "borrower kept nothing");
    }

    /// The attack's steps without the exploit's assertions: after one sign-and-remove the
    /// NFT is gone, a second signature is refused, the pool stays open and the lender can
    /// still liquidate the 100 USD loan.
    function test_patched_secondSignRefusedAndLiquidationWorks() public {
        (Token token, Vault vault, Factory factory, Lend lend) = _deploy();
        token.mint(address(lend), 100e18);
        lend.borrow(NFT, 1, 100e18);
        assertEq(lend.debt(NFT, 1), 100e18, "loan booked");

        factory.signMultiAssetVault(NFT, 1);
        factory.remove(NFT, 1);
        assertFalse(vault.getHeldTokenExistence(NFT, 1), "include slot cleared");
        assertEq(factory.nftRemoved(), 1, "one removal");

        vm.expectRevert(bytes("not held"));
        factory.signMultiAssetVault(NFT, 1);
        assertEq(factory.nftRemoved(), 1, "still one removal");
        assertFalse(vault.closed(), "pool stays open");

        lend.liquidate(NFT, 1);
        assertEq(lend.debt(NFT, 1), 0, "debt cleared by liquidation");
    }

    /// Honest flow: each NFT is removed once; removing both included NFTs closes the pool
    /// exactly when nftRemoved reaches nftsInPool.
    function test_patched_removeAllClosesPoolOnce() public {
        (, Vault vault, Factory factory,) = _deploy();

        factory.signMultiAssetVault(NFT, 1);
        factory.remove(NFT, 1);
        assertFalse(vault.closed(), "open after first NFT");

        vm.prank(address(0xB0B));
        factory.signMultiAssetVault(NFT, 2);
        vm.prank(address(0xB0B));
        factory.remove(NFT, 2);

        assertEq(factory.nftRemoved(), 2, "two NFTs removed");
        assertTrue(vault.closed(), "closed once every NFT is out");
        assertFalse(vault.getHeldTokenExistence(NFT, 1), "id 1 cleared");
        assertFalse(vault.getHeldTokenExistence(NFT, 2), "id 2 cleared");
    }

    function _deploy() internal returns (Token token, Vault vault, Factory factory, Lend lend) {
        token = new Token();
        vault = new Vault();
        factory = new Factory(vault, 2);
        lend = new Lend(vault, token);
        vault.setFactory(address(factory));
        factory.include(NFT, 1, address(this));
        factory.include(NFT, 2, address(0xB0B));
    }
}
