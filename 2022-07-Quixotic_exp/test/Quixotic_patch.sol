// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Quixotic ExchangeV4 (Jul 2022) unsigned-buyer allowance drain.
//
// The fix (patch/fix.diff) is the guard Quixotic shipped in ExchangeV5: fillSellOrder (and
// fillDutchAuctionOrder, which has the same unsigned `buyer`) require
// `paymentERC20 == address(0)` and are paid only from msg.value, so the exchange can no longer
// pull ERC-20 from a `buyer` that the seller's signature does not cover. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/ExchangeV4.sol) compiled with the
// on-chain contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2022-07-Quixotic_exp --match-path test/Quixotic_patch.sol -vv

interface IQuixotic {
    struct DutchAuctionOrder {
        address payable seller;
        address contractAddress;
        uint256 tokenId;
        uint256 startTime;
        uint256 endTime;
        uint256 startPrice;
        uint256 endPrice;
        uint256 quantity;
        uint256 createdAtBlockNumber;
        address paymentERC20;
    }

    function fillSellOrder(
        address seller,
        address contractAddress,
        uint256 tokenId,
        uint256 startTime,
        uint256 expiration,
        uint256 price,
        uint256 quantity,
        uint256 createdAtBlockNumber,
        address paymentERC20,
        bytes memory signature,
        address buyer
    ) external payable;

    function fillBuyOrder(
        address buyer,
        address contractAddress,
        uint256 tokenId,
        uint256 startTime,
        uint256 expiration,
        uint256 price,
        uint256 quantity,
        address paymentERC20,
        bytes memory signature,
        address seller
    ) external payable;

    function fillDutchAuctionOrder(DutchAuctionOrder memory order, bytes memory signature, address buyer)
        external
        payable;
}

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
}

/// Minimal ERC-1155 for the honest-user flows (approval enforced like a real 1155).
contract MockERC1155 {
    mapping(uint256 => mapping(address => uint256)) public balanceOf;
    mapping(address => mapping(address => bool)) public isApprovedForAll;

    function supportsInterface(bytes4 id) external pure returns (bool) {
        return id == 0x01ffc9a7 || id == 0xd9b67a26;
    }

    function mint(address to, uint256 id, uint256 amount) external {
        balanceOf[id][to] += amount;
    }

    function setApprovalForAll(address operator, bool approved) external {
        isApprovedForAll[msg.sender][operator] = approved;
    }

    function safeTransferFrom(address from, address to, uint256 id, uint256 amount, bytes calldata) external {
        require(from == msg.sender || isApprovedForAll[from][msg.sender], "not approved");
        balanceOf[id][from] -= amount;
        balanceOf[id][to] += amount;
    }
}

contract QuixoticPatchTest is Test {
    IQuixotic constant EXCHANGE = IQuixotic(0x065e8A87b8F11aED6fAcf9447aBe5E8C5D7502b6);
    IERC20Min constant OP = IERC20Min(0x4200000000000000000000000000000000000042);
    address constant ATTACKER = 0x0A0805082EA0fc8bfdCc6218a986efda6704eFE5;
    address constant VICTIM = 0x4D9618239044A2aB2581f0Cc954D28873AFA4D7B;
    address constant DUMMY_NFT = 0xbe81eabDBD437CbA43E4c1c330C63022772C2520;
    address constant MAKER_WALLET = 0xeC1557A67d4980C948cD473075293204F4D280fd;
    uint256 constant MAX_MINUS_2 =
        115_792_089_237_316_195_423_570_985_008_687_907_853_269_984_665_640_564_039_457_584_007_913_129_639_934;
    uint256 constant PRICE = 2_736_191_871_050_436_050_944; // the victim's whole OP balance
    bytes constant SIG =
        hex"28bc2ff1634b13821eac466ef6875c44f1f556d00d3cafce02da07b217da395131294339d96a01922b83f8e3c67e74652198b3a6db79d7ddd48807b9ec6ae0491c";

    string constant PATCHED_RUNTIME = "patch/runtime/0x065e8a87b8f11aed6facf9447abe5e8c5d7502b6.hex";

    bytes32 constant DOMAIN_SEPARATOR = keccak256(
        abi.encode(
            keccak256("EIP712Domain(string name,string version)"), keccak256(bytes("Quixotic")), keccak256(bytes("4"))
        )
    );
    bytes32 constant SELLORDER_TYPEHASH = keccak256(
        "SellOrder(address seller,address contractAddress,uint256 tokenId,uint256 startTime,uint256 expiration,uint256 price,uint256 quantity,uint256 createdAtBlockNumber,address paymentERC20)"
    );
    bytes32 constant BUYORDER_TYPEHASH = keccak256(
        "BuyOrder(address buyer,address contractAddress,uint256 tokenId,uint256 startTime,uint256 expiration,uint256 price,uint256 quantity,address paymentERC20)"
    );
    bytes32 constant DUTCH_TYPEHASH = keccak256(
        "DutchAuctionOrder(address seller,address contractAddress,uint256 tokenId,uint256 startTime,uint256 endTime,uint256 startPrice,uint256 endPrice,uint256 quantity,uint256 createdAtBlockNumber,address paymentERC20)"
    );

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8550", 13_591_383);
        vm.label(address(EXCHANGE), "ExchangeV4");
        vm.label(address(OP), "OP");
        vm.label(VICTIM, "Victim");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(address(EXCHANGE), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The DeFiHackLabs attack from test/Quixotic_exp.sol: the attacker's own signed sell order
    /// for a junk ERC-1155, priced at the victim's OP balance, with the victim named as `buyer`.
    function _attack() internal {
        vm.prank(ATTACKER);
        EXCHANGE.fillSellOrder(
            ATTACKER, DUMMY_NFT, 1, 0, MAX_MINUS_2, PRICE, 1, MAX_MINUS_2, address(OP), SIG, VICTIM
        );
    }

    /// Control: on the original code the victim's OP is pulled and 97.5% lands on the attacker.
    function test_vulnerable_drainsVictimAllowance() public {
        uint256 attackerBefore = OP.balanceOf(ATTACKER);
        uint256 victimBefore = OP.balanceOf(VICTIM);
        _attack();
        uint256 gained = OP.balanceOf(ATTACKER) - attackerBefore;
        uint256 lost = victimBefore - OP.balanceOf(VICTIM);
        emit log_named_decimal_uint("vulnerable: attacker gained OP", gained, 18);
        emit log_named_decimal_uint("vulnerable: victim lost OP", lost, 18);
        assertEq(lost, PRICE, "victim charged the full price");
        assertEq(gained, 2_667_787_074_274_175_149_671, "attacker receives 97.5%");
    }

    /// Patched: the same call reverts and no OP moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 attackerBefore = OP.balanceOf(ATTACKER);
        uint256 victimBefore = OP.balanceOf(VICTIM);
        uint256 makerBefore = OP.balanceOf(MAKER_WALLET);
        uint256 allowanceBefore = OP.allowance(VICTIM, address(EXCHANGE));

        vm.expectRevert(bytes("ERC20 payments are disabled."));
        _attack();

        emit log_named_decimal_uint("patched: victim OP after", OP.balanceOf(VICTIM), 18);
        emit log_named_decimal_uint("patched: attacker OP after", OP.balanceOf(ATTACKER), 18);
        assertEq(OP.balanceOf(VICTIM), victimBefore, "victim keeps its OP");
        assertEq(OP.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
        assertEq(OP.balanceOf(MAKER_WALLET), makerBefore, "no fee taken from the victim");
        assertEq(OP.allowance(VICTIM, address(EXCHANGE)), allowanceBefore, "allowance untouched");
    }

    /// Patched: the dutch-auction fill had the same unsigned `buyer`; an ERC-20 auction is refused too.
    function test_patched_erc20DutchAuctionRefused() public {
        _applyPatch();
        (address seller, uint256 pk) = makeAddrAndKey("dutchSeller");
        MockERC1155 nft = new MockERC1155();
        nft.mint(seller, 7, 1);
        vm.prank(seller);
        nft.setApprovalForAll(address(EXCHANGE), true);

        IQuixotic.DutchAuctionOrder memory o = IQuixotic.DutchAuctionOrder({
            seller: payable(seller),
            contractAddress: address(nft),
            tokenId: 7,
            startTime: block.timestamp - 1,
            endTime: block.timestamp + 1 days,
            startPrice: 100 ether,
            endPrice: 50 ether,
            quantity: 1,
            createdAtBlockNumber: block.number,
            paymentERC20: address(OP)
        });
        bytes32 structHash = keccak256(
            abi.encode(
                DUTCH_TYPEHASH,
                o.seller,
                o.contractAddress,
                o.tokenId,
                o.startTime,
                o.endTime,
                o.startPrice,
                o.endPrice,
                o.quantity,
                o.createdAtBlockNumber,
                o.paymentERC20
            )
        );
        bytes memory sig = _sign(pk, structHash);
        uint256 victimBefore = OP.balanceOf(VICTIM);

        vm.expectRevert(bytes("ERC20 payments are disabled."));
        EXCHANGE.fillDutchAuctionOrder(o, sig, VICTIM);
        assertEq(OP.balanceOf(VICTIM), victimBefore, "victim keeps its OP");
        assertEq(nft.balanceOf(7, seller), 1, "NFT not moved");
    }

    /// Patched: an honest ETH sale still fills; NFT to the buyer, 2.5% to the maker wallet, rest to the seller.
    function test_patched_ethSellOrderStillFills() public {
        _applyPatch();
        (address seller, uint256 pk) = makeAddrAndKey("seller");
        address buyer = makeAddr("buyer");
        MockERC1155 nft = new MockERC1155();
        nft.mint(seller, 1, 1);
        vm.prank(seller);
        nft.setApprovalForAll(address(EXCHANGE), true);

        bytes memory sig = _sign(
            pk,
            keccak256(
                abi.encode(
                    SELLORDER_TYPEHASH,
                    seller,
                    address(nft),
                    uint256(1),
                    block.timestamp - 1,
                    block.timestamp + 1 days,
                    1 ether,
                    uint256(1),
                    block.number,
                    address(0)
                )
            )
        );

        vm.deal(buyer, 1 ether);
        uint256 makerBefore = MAKER_WALLET.balance;
        vm.prank(buyer);
        _fillEthSellOrder(Fill(seller, address(nft), sig, buyer));

        assertEq(nft.balanceOf(1, buyer), 1, "buyer received the NFT");
        assertEq(MAKER_WALLET.balance - makerBefore, 0.025 ether, "2.5% maker fee");
        assertEq(seller.balance, 0.975 ether, "seller paid the rest");
        emit log_named_decimal_uint("patched ETH sale: seller received", seller.balance, 18);
    }

    /// Patched: ERC-20 offers (fillBuyOrder) still work: there the payer is the signer of the order.
    function test_patched_signedErc20OfferStillFills() public {
        _applyPatch();
        (address buyer, uint256 pk) = makeAddrAndKey("offerBuyer");
        address seller = makeAddr("offerSeller");
        MockERC1155 nft = new MockERC1155();
        nft.mint(seller, 3, 1);
        vm.prank(seller);
        nft.setApprovalForAll(address(EXCHANGE), true);

        uint256 price = 100 ether;
        vm.prank(VICTIM); // fund the buyer with OP from an existing holder
        OP.transfer(buyer, price);
        vm.prank(buyer);
        OP.approve(address(EXCHANGE), price);

        bytes memory sig = _sign(
            pk,
            keccak256(
                abi.encode(
                    BUYORDER_TYPEHASH, buyer, address(nft), uint256(3), block.timestamp - 1, block.timestamp + 1 days, price, uint256(1), address(OP)
                )
            )
        );

        uint256 makerBefore = OP.balanceOf(MAKER_WALLET);
        vm.prank(seller);
        _fillOpBuyOrder(Fill(seller, address(nft), sig, buyer), price);

        assertEq(nft.balanceOf(3, buyer), 1, "buyer received the NFT");
        assertEq(OP.balanceOf(buyer), 0, "buyer paid the signed price");
        assertEq(OP.balanceOf(MAKER_WALLET) - makerBefore, 2.5 ether, "2.5% maker fee");
        assertEq(OP.balanceOf(seller), 97.5 ether, "seller paid the rest");
    }

    struct Fill {
        address seller;
        address nft;
        bytes sig;
        address buyer;
    }

    /// Kept separate from the test body to stay under the legacy codegen's stack limit.
    function _fillEthSellOrder(Fill memory f) internal {
        EXCHANGE.fillSellOrder{value: 1 ether}(
            f.seller, f.nft, 1, block.timestamp - 1, block.timestamp + 1 days, 1 ether, 1, block.number, address(0), f.sig, f.buyer
        );
    }

    function _fillOpBuyOrder(Fill memory f, uint256 price) internal {
        EXCHANGE.fillBuyOrder(
            f.buyer, f.nft, 3, block.timestamp - 1, block.timestamp + 1 days, price, 1, address(OP), f.sig, f.seller
        );
    }

    function _sign(uint256 pk, bytes32 structHash) internal pure returns (bytes memory) {
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR, structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, digest);
        return abi.encodePacked(r, s, v);
    }
}
