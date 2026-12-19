// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched FantiumNFTV1: the shadowed _owners mapping is gone and exists()
// reads ERC721 ownerOf. Exploit and FantiumOneOwner are unchanged.
import "../patch/src/test/28052-fantiumnftv1-owners-shadows-erc721upgradeable-owners-mixbyte.sol";

// The control (the lock succeeds on the original code) is
// test/28052-fantiumnftv1-owners-shadows-erc721upgradeable-owners-mixbyte_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract FantiumOwnersShadowPatchTest is Test {
    /// Same run() against the patched NFT. exists(1000000) is true, so the
    /// exploit's require that it is false reverts and nothing stays locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("exists"));
        e.run();

        assertEq(e.token().balanceOf(address(e.nft())), 0, "proceeds not stuck");
        assertEq(e.token().balanceOf(address(e.alice())), 0, "alice unpaid");
        assertEq(e.nft().ownerOf(1_000_000), address(0), "token not left minted");
        assertFalse(e.nft().exists(1_000_000), "unminted exists");
        assertEq(e.stuck(), 0, "stuck rolled back");
        assertFalse(e.existsFlag(), "flag rolled back");
        assertFalse(e.ownerMoved(), "move rolled back");
        assertFalse(e.ownerClaimed(), "claim rolled back");

        console2.log("reverted", "exists");
        console2.log("nft proceeds balance", e.token().balanceOf(address(e.nft())));
        console2.log("alice balance", e.token().balanceOf(address(e.alice())));
        console2.log("owner after revert", e.nft().ownerOf(1_000_000));
    }

    /// Honest path: exists follows ownerOf, Alice claims 1000000 and transfers
    /// token 1000000. A caller who is not the owner cannot move it.
    function test_patched_ownerCanClaimAndTransfer() public {
        Proceeds token = new Proceeds();
        FantiumNFTV1 nft = new FantiumNFTV1(token);
        Holder alice = new Holder();
        address bob = address(0xB0B);

        assertFalse(nft.exists(1_000_000), "before mint");
        token.mint(address(nft), 1_000_000 ether);
        nft.mint(address(alice), 1_000_000);
        nft.note(1_000_000 ether);

        assertTrue(nft.exists(1_000_000), "exists");
        assertEq(nft.ownerOf(1_000_000), address(alice), "owner");
        assertFalse(nft.exists(1_000_001), "other id");

        assertTrue(alice.tryClaim(address(nft), 1_000_000), "claim");
        assertEq(token.balanceOf(address(alice)), 1_000_000 ether, "paid");
        assertEq(token.balanceOf(address(nft)), 0, "nft empty");
        assertEq(nft.proceeds(), 0, "proceeds cleared");

        assertTrue(alice.tryTransfer(address(nft), bob, 1_000_000), "transfer");
        assertEq(nft.ownerOf(1_000_000), bob, "bob");
        assertTrue(nft.exists(1_000_000), "still exists");

        (bool attackerMoved,) = address(nft).call(
            abi.encodeWithSignature(
                "transferFrom(address,address,uint256)", bob, address(this), uint256(1_000_000)
            )
        );
        assertFalse(attackerMoved, "non-owner blocked");
        assertEq(nft.ownerOf(1_000_000), bob, "stays with bob");

        console2.log("exists", nft.exists(1_000_000));
        console2.log("alice received", token.balanceOf(address(alice)));
        console2.log("owner is bob", nft.ownerOf(1_000_000) == bob);
        console2.log("non-owner moved", attackerMoved);
    }
}
