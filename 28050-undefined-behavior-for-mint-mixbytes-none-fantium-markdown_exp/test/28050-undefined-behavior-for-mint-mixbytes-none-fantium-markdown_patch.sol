// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FantiumMinterV1.mint
// calls fantiumNFTContract.mintTo(_to, thisTokenId), the recipient MixBytes
// required and recorded as fixed in fdb089fa. Everything else is the vulnerable
// file, including Exploit.run and mintFixed.
import "../patch/src/test/28050-undefined-behavior-for-mint-mixbytes-none-fantium-markdown.sol";

// Patch verification for finding 28050 (FantiumMinterV1.mint sends the NFT to msg.sender).
// The control (the fan keeps token 1000000 on the original code) is the PoC's own test,
// test/28050-undefined-behavior-for-mint-mixbytes-none-fantium-markdown_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding28050PatchTest is Test {
    address internal constant ATHLETE = address(0x90F79bf6EB2c4f870365E785982E1f101E93b906);
    address internal constant PROCEEDS = address(0xCAFE);
    uint256 internal constant PRICE = 100000000000000;
    uint256 internal constant TOKEN_ID = 1000000;

    /// Same run, patched minter: mint gives token 1000000 to the athlete, so the
    /// exploit's check that the fan owns it reverts and the mint is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(this), PRICE);

        vm.expectRevert(bytes("fan owns it"));
        e.run{value: PRICE}();

        assertEq(e.nft().ownerOf(TOKEN_ID), address(0), "rolled back");
        assertEq(e.nft().balanceOf(ATHLETE), 0, "athlete");
        assertEq(e.nft().balanceOf(address(e)), 0, "fan");
        assertEq(PROCEEDS.balance, 0, "proceeds");
        assertEq(address(e).balance, 0, "exploit eth");
        assertEq(address(this).balance, PRICE, "payment returned");

        // The same price and the same _to, on the same minter, now deliver the token.
        e.minter().mint{value: PRICE}(ATHLETE, 1);
        assertEq(e.nft().ownerOf(TOKEN_ID), ATHLETE, "athlete owns it");
        assertEq(e.nft().balanceOf(ATHLETE), 1, "athlete balance");
        assertEq(e.nft().balanceOf(address(e)), 0, "fan still 0");
        assertEq(e.nft().balanceOf(address(this)), 0, "caller 0");
        assertEq(PROCEEDS.balance, PRICE, "proceeds paid");

        console2.log("patched owner", e.nft().ownerOf(TOKEN_ID));
        console2.log("athlete balance", e.nft().balanceOf(ATHLETE));
        console2.log("fan balance", e.nft().balanceOf(address(e)));
        console2.log("proceeds", PROCEEDS.balance);
    }

    /// An honest mint names the owner. The athlete receives collection 1, the caller
    /// can receive collection 2, and the price, zero-address, and duplicate checks hold.
    function test_patched_mintDeliversToNamedOwner() public {
        FantiumNFT nft = new FantiumNFT();
        FantiumMinterV1 minter = new FantiumMinterV1(nft);
        vm.deal(address(this), 3 * PRICE);

        minter.mint{value: PRICE}(ATHLETE, 1);
        assertEq(nft.ownerOf(TOKEN_ID), ATHLETE, "athlete owns 1000000");
        assertEq(nft.balanceOf(ATHLETE), 1, "athlete");
        assertEq(nft.balanceOf(address(this)), 0, "caller has 0");
        assertEq(PROCEEDS.balance, PRICE, "first payment");

        minter.mint{value: PRICE}(address(this), 2);
        assertEq(nft.ownerOf(2_000_000), address(this), "caller owns 2000000");
        assertEq(nft.balanceOf(address(this)), 1, "caller");
        assertEq(nft.balanceOf(ATHLETE), 1, "athlete unchanged");
        assertEq(PROCEEDS.balance, 2 * PRICE, "second payment");

        vm.expectRevert(bytes("to"));
        minter.mint{value: PRICE}(address(0), 3);

        vm.expectRevert(bytes("price"));
        minter.mint{value: PRICE - 1}(ATHLETE, 3);

        vm.expectRevert(bytes("exists"));
        minter.mint{value: PRICE}(ATHLETE, 1);

        assertEq(nft.ownerOf(TOKEN_ID), ATHLETE, "still the athlete");
        assertEq(nft.balanceOf(ATHLETE), 1, "not minted twice");
        assertEq(PROCEEDS.balance, 2 * PRICE, "failed mints paid nothing");

        console2.log("honest athlete", nft.ownerOf(TOKEN_ID));
        console2.log("honest caller", nft.ownerOf(2_000_000));
        console2.log("proceeds", PROCEEDS.balance);
    }
}
