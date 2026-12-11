// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the TreasureDAO marketplace zero-quantity buy (Arbitrum, March 2022).
//
// The fix (patch/fix.diff): TreasureMarketplace.buyItem requires `_quantity > 0`
// ("Nothing to buy") and, for an ERC721, `_quantity == 1` -- the two buy-path checks of
// Treasure's own "fix 0 quantity bug" commit (cf27ad4). The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
// The router TreasureMarketplaceBuyer is unchanged.
//
// Run offline: _shared/run_poc.sh 2022-03-TreasureDAO_exp --match-path test/TreasureDAO_patch.sol -vv

interface IERC721Min {
    function ownerOf(uint256 tokenId) external view returns (address);
    function balanceOf(address owner) external view returns (uint256);
}

interface IERC20Min {
    function balanceOf(address owner) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
}

interface ITreasureMarketplaceBuyer {
    function buyItem(address _nftAddress, uint256 _tokenId, address _owner, uint256 _quantity, uint256 _pricePerItem)
        external;
}

interface ITreasureMarketplace {
    function listings(address, uint256, address)
        external
        view
        returns (uint256 quantity, uint256 pricePerItem, uint256 expirationTime);
    function fee() external view returns (uint256);
    function feeReceipient() external view returns (address);
}

address constant SMOL_BRAIN = 0x6325439389E0797Ab35752B4F43a14C004f22A9c;
address constant BUYER = 0x812cdA2181ed7c45a35a691E0C85E231D218E273; // TreasureMarketplaceBuyer (router)
address constant MARKETPLACE = 0x2E3b85F85628301a0Bce300Dee3A6B04195A15Ee; // TreasureMarketplace (patched)
address constant MAGIC = 0x539bdE0d7Dbd336b79148AA742883198BBF60342;
uint256 constant TOKEN_ID = 3557;
uint256 constant PRICE_PER_ITEM = 6_969_000_000_000_000_000_000;

/// The attack from test/TreasureDAO_exp.sol (testExploit + onERC721Received), moved into its
/// own contract so it can run against both versions.
contract TreasureDAOAttacker {
    function run() external {
        address owner = IERC721Min(SMOL_BRAIN).ownerOf(TOKEN_ID);
        ITreasureMarketplaceBuyer(BUYER).buyItem(SMOL_BRAIN, TOKEN_ID, owner, 0, PRICE_PER_ITEM);
    }

    function onERC721Received(address, address, uint256, bytes memory) public virtual returns (bytes4) {
        return this.onERC721Received.selector;
    }
}

contract TreasureDAOPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x2e3b85f85628301a0bce300dee3a6b04195a15ee.hex";

    address seller;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8547", 7_322_694); // same fork as the PoC
        seller = IERC721Min(SMOL_BRAIN).ownerOf(TOKEN_ID);
        vm.label(BUYER, "TreasureMarketplaceBuyer");
        vm.label(MARKETPLACE, "TreasureMarketplace");
        vm.label(SMOL_BRAIN, "SmolBrain");
        vm.label(MAGIC, "MAGIC");
    }

    function _applyPatch() internal {
        vm.etch(MARKETPLACE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original code the zero-quantity buy takes SmolBrain #3557 for 0 MAGIC.
    function test_vulnerable_zeroQuantityBuyStealsNft() public {
        TreasureDAOAttacker attacker = new TreasureDAOAttacker();
        uint256 sellerMagicBefore = IERC20Min(MAGIC).balanceOf(seller);
        attacker.run();
        emit log_named_address("vulnerable: owner of #3557", IERC721Min(SMOL_BRAIN).ownerOf(TOKEN_ID));
        emit log_named_uint("vulnerable: seller MAGIC received", IERC20Min(MAGIC).balanceOf(seller) - sellerMagicBefore);
        assertEq(IERC721Min(SMOL_BRAIN).ownerOf(TOKEN_ID), address(attacker), "attacker took the NFT");
        assertEq(IERC721Min(SMOL_BRAIN).balanceOf(address(attacker)), 1);
        assertEq(IERC20Min(MAGIC).balanceOf(seller), sellerMagicBefore, "seller paid nothing");
    }

    /// The patched marketplace: the same attack reverts and the NFT stays with the seller.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        TreasureDAOAttacker attacker = new TreasureDAOAttacker();
        (uint256 qBefore, uint256 pBefore,) = ITreasureMarketplace(MARKETPLACE).listings(SMOL_BRAIN, TOKEN_ID, seller);

        vm.expectRevert(bytes("Nothing to buy"));
        attacker.run();

        emit log_named_address("patched: owner of #3557", IERC721Min(SMOL_BRAIN).ownerOf(TOKEN_ID));
        emit log_named_uint("patched: attacker SmolBrain balance", IERC721Min(SMOL_BRAIN).balanceOf(address(attacker)));
        assertEq(IERC721Min(SMOL_BRAIN).ownerOf(TOKEN_ID), seller, "NFT stays with the seller");
        assertEq(IERC721Min(SMOL_BRAIN).balanceOf(address(attacker)), 0, "attacker gets nothing");
        (uint256 qAfter, uint256 pAfter,) = ITreasureMarketplace(MARKETPLACE).listings(SMOL_BRAIN, TOKEN_ID, seller);
        assertEq(qAfter, qBefore, "listing quantity unchanged");
        assertEq(pAfter, pBefore, "listing price unchanged");
    }

    /// The patch keeps the marketplace working: an honest buy of quantity 1 through the router
    /// pays the full listing price (seller + fee) and delivers the NFT.
    function test_patched_honestBuyPaysFullPrice() public {
        _applyPatch();
        address alice = makeAddr("alice");
        deal(MAGIC, alice, PRICE_PER_ITEM);
        vm.prank(alice);
        IERC20Min(MAGIC).approve(BUYER, PRICE_PER_ITEM);

        address feeTo = ITreasureMarketplace(MARKETPLACE).feeReceipient();
        uint256 feeAmount = PRICE_PER_ITEM * ITreasureMarketplace(MARKETPLACE).fee() / 10_000;
        uint256 sellerBefore = IERC20Min(MAGIC).balanceOf(seller);
        uint256 feeBefore = IERC20Min(MAGIC).balanceOf(feeTo);

        vm.prank(alice);
        ITreasureMarketplaceBuyer(BUYER).buyItem(SMOL_BRAIN, TOKEN_ID, seller, 1, PRICE_PER_ITEM);

        emit log_named_decimal_uint("patched: seller received MAGIC", IERC20Min(MAGIC).balanceOf(seller) - sellerBefore, 18);
        emit log_named_decimal_uint("patched: fee received MAGIC", IERC20Min(MAGIC).balanceOf(feeTo) - feeBefore, 18);
        assertEq(IERC721Min(SMOL_BRAIN).ownerOf(TOKEN_ID), alice, "alice owns the NFT");
        assertEq(IERC20Min(MAGIC).balanceOf(alice), 0, "alice paid the full price");
        assertEq(IERC20Min(MAGIC).balanceOf(seller), sellerBefore + PRICE_PER_ITEM - feeAmount, "seller paid");
        assertEq(IERC20Min(MAGIC).balanceOf(feeTo), feeBefore + feeAmount, "fee paid");
        (uint256 q,,) = ITreasureMarketplace(MARKETPLACE).listings(SMOL_BRAIN, TOKEN_ID, seller);
        assertEq(q, 0, "listing consumed");
    }
}
