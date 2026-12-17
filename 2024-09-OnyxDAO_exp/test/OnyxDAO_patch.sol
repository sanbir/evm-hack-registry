// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";
import "./OnyxDAO_exp.sol";

// Patch verification for the Onyx Protocol (OnyxDAO, Sep 2024) NFTLiquidation exploit.
//
// The fix (patch/fix.diff): NFTLiquidation.liquidateWithSingleRepayFresh() requires that the
// caller-supplied oTokenRepay and oTokenCollateral are markets listed in the comptroller
// (Comptroller.markets(oToken).isListed) before it calls anything on them. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/NFTLiquidation.sol) compiled with
// the on-chain contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
// NFTLiquidationProxy delegatecalls into the implementation at NFT_LIQUIDATION_IMPL, so the test
// etches that address.
//
// Run offline: _shared/run_poc.sh 2024-09-OnyxDAO_exp -vv

interface IOnyxMarket {
    function mint(uint256 tokenId) external returns (uint256);
    function borrow(uint256 amount) external returns (uint256);
    function borrowBalanceCurrent(address account) external returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function getCash() external view returns (uint256);
}

interface IOnyxComptroller {
    function enterMarkets(address[] calldata oTokens) external returns (uint256[] memory);
    function getAccountLiquidity(address account) external view returns (uint256, uint256, uint256);
    function oracle() external view returns (address);
    function markets(address oToken) external view returns (bool, uint256, bool);
}

interface IOnyxOracle {
    function getUnderlyingPrice(address oToken) external view returns (uint256);
}

interface INFTLiquidation {
    function liquidateWithSingleRepay(address payable borrower, address oTokenCollateral, address oTokenRepay, uint256 repayAmount)
        external
        payable;
    function getSingleTokenExtraRepayAmount(address payable borrower, address oTokenCollateral, address oTokenRepay, uint256 repayAmount)
        external
        view
        returns (uint256);
    function extraRepayAmount() external view returns (uint256);
}

interface IERC721Min {
    function ownerOf(uint256 tokenId) external view returns (address);
    function approve(address to, uint256 tokenId) external;
}

contract OnyxDAOPatchTest is Test {
    address constant NFT_LIQUIDATION_IMPL = 0xf10Bc5bE84640236C71173D1809038af4eE19002;
    string constant PATCHED_RUNTIME = "patch/runtime/0xf10bc5be84640236c71173d1809038af4ee19002.hex";

    address constant oMAYC = 0x93069250CFEF3514334ead881FCCc407b855123e; // OErc721 market, underlying MAYC
    address constant MAYC = 0x60E4d786628Fea6478F785A6d7e704777c86a7c6;
    uint256 constant MAYC_ID = 1;
    address constant OMAYC_IRM = 0x5777eCea139E7E3d76C9Ea2Da694ddf9623Db25A; // oMAYC interestRateModel
    bytes constant OMAYC_IRM_CODE = hex"608060405234801561001057600080fd5b506004361061007d5760003560e01c80638726bb891161005b5780638726bb8914610102578063a385fb961461010a578063b816881614610112578063f14039de146101415761007d565b806315f24053146100825780632191f92a146100bd5780636e71e2d8146100d9575b600080fd5b6100ab6004803603606081101561009857600080fd5b5080359060208101359060400135610149565b60408051918252519081900360200190f35b6100c56101a3565b604080519115158252519081900360200190f35b6100ab600480360360608110156100ef57600080fd5b50803590602081013590604001356101a8565b6100ab6101fa565b6100ab610200565b6100ab6004803603608081101561012857600080fd5b5080359060208101359060408101359060600135610207565b6100ab610286565b6000806101578585856101a8565b905061019860015461018c670de0b6b3a76400006101806000548661028c90919063ffffffff16565b9063ffffffff6102ee16565b9063ffffffff61033016565b9150505b9392505050565b600181565b6000826101b75750600061019c565b6101f26101da836101ce878763ffffffff61033016565b9063ffffffff61038a16565b61018085670de0b6b3a764000063ffffffff61028c16565b949350505050565b60005481565b6220148081565b600080610222670de0b6b3a76400008463ffffffff61038a16565b90506000610231878787610149565b90506000610251670de0b6b3a7640000610180848663ffffffff61028c16565b905061027a670de0b6b3a76400006101808361026e8c8c8c6101a8565b9063ffffffff61028c16565b98975050505050505050565b60015481565b60008261029b575060006102e8565b828202828482816102a857fe5b04146102e55760405162461bcd60e51b81526004018080602001828103825260218152602001806104c96021913960400191505060405180910390fd5b90505b92915050565b60006102e583836040518060400160405280601a81526020017f536166654d6174683a206469766973696f6e206279207a65726f0000000000008152506103cc565b6000828201838110156102e5576040805162461bcd60e51b815260206004820152601b60248201527f536166654d6174683a206164646974696f6e206f766572666c6f770000000000604482015290519081900360640190fd5b60006102e583836040518060400160405280601f81526020017f536166654d6174683a207375627472616374696f6e20756e646572666c6f770081525061046e565b600081836104585760405162461bcd60e51b81526004018080602001828103825283818151815260200191508051906020019080838360005b8381101561041d578181015183820152602001610405565b50505050905090810190601f16801561044a5780820380516001836020036101000a031916815260200191505b509250505060405180910390fd5b50600083858161046457fe5b0495945050505050565b600081848411156104c05760405162461bcd60e51b815260206004820181815283516024840152835190928392604490910191908501908083836000831561041d578181015183820152602001610405565b50505090039056fe536166654d6174683a206d756c7469706c69636174696f6e206f766572666c6f77a265627a7a72315820a96c5aa2f9b36871ffdc42ab4a8c4dc72f5104d0dd59de93d868fb549593bdf964736f6c63430005100032";

    address attacker = makeAddr("attacker");

    function setUp() public virtual {
        vm.createSelectFork("http://127.0.0.1:8545", 20_834_658 - 1);
        vm.label(NFT_LIQUIDATION_IMPL, "NFTLiquidation");
        vm.label(NFTLiquidationProxy, "NFTLiquidationProxy");
    }

    function _applyPatch() internal {
        vm.etch(NFT_LIQUIDATION_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    struct Cash {
        uint256 xcn;
        uint256 dai;
        uint256 btc;
        uint256 usdt;
        uint256 vusd;
    }

    function _cash() internal view returns (Cash memory c) {
        c.xcn = IOnyxMarket(oXCN).getCash();
        c.dai = IOnyxMarket(oDAI).getCash();
        c.btc = IOnyxMarket(oBTC).getCash();
        c.usdt = IOnyxMarket(oUSDT).getCash();
        c.vusd = IOnyxMarket(oVUSD).getCash();
    }

    /// Control: on the original NFTLiquidation the DeFiHackLabs attack empties the cash markets.
    function test_vulnerable_exploitDrainsMarkets() public {
        Cash memory before = _cash();
        vm.startPrank(attacker);
        AttackerC attackerC = new AttackerC{salt: bytes32(0)}(); // CREATE2: the dump has code at the CREATE address
        attackerC.attack();
        vm.stopPrank();

        Cash memory afterC = _cash();
        emit log_named_decimal_uint("vulnerable: attacker VUSD", IERC20(VUSD).balanceOf(attacker), 6);
        emit log_named_decimal_uint("vulnerable: attacker XCN", IERC20(XCN).balanceOf(attacker), 18);
        emit log_named_decimal_uint("vulnerable: attacker USDT", IERC20(_USDT).balanceOf(attacker), 6);
        emit log_named_decimal_uint("vulnerable: oXCN cash after", afterC.xcn, 18);
        assertGt(IERC20(VUSD).balanceOf(attacker), 3_000_000e6, "attacker extracts > 3M VUSD");
        assertEq(IERC20(XCN).balanceOf(attacker), before.xcn, "oXCN cash goes to the attacker");
        assertEq(afterC.xcn, 0, "oXCN emptied");
        assertEq(afterC.usdt, 0, "oUSDT emptied");
    }

    /// The patched router refuses the fake oTokenRepay; the whole flash-loan tx reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        Cash memory before = _cash();

        vm.startPrank(attacker);
        AttackerC attackerC = new AttackerC{salt: bytes32(0)}(); // CREATE2: the dump has code at the CREATE address
        vm.expectRevert(bytes("market not listed"));
        attackerC.attack();
        vm.stopPrank();

        Cash memory afterC = _cash();
        emit log_named_decimal_uint("patched: attacker VUSD", IERC20(VUSD).balanceOf(attacker), 6);
        emit log_named_decimal_uint("patched: oVUSD cash", afterC.vusd, 6);
        emit log_named_decimal_uint("patched: oXCN cash", afterC.xcn, 18);
        assertEq(IERC20(VUSD).balanceOf(attacker), 0, "no VUSD extracted");
        assertEq(IERC20(XCN).balanceOf(attacker), 0, "no XCN extracted");
        assertEq(IERC20(DAI).balanceOf(attacker), 0, "no DAI extracted");
        assertEq(IERC20(BTC).balanceOf(attacker), 0, "no WBTC extracted");
        assertEq(IERC20(_USDT).balanceOf(attacker), 0, "no USDT extracted");
        assertEq(afterC.xcn, before.xcn, "oXCN cash intact");
        assertEq(afterC.dai, before.dai, "oDAI cash intact");
        assertEq(afterC.btc, before.btc, "oBTC cash intact");
        assertEq(afterC.usdt, before.usdt, "oUSDT cash intact");
        assertEq(afterC.vusd, before.vusd, "oVUSD cash intact");
        assertEq(INFTLiquidation(NFTLiquidationProxy).extraRepayAmount(), 0);
    }

    /// Real on-chain state at block 20,834,657 that the attack never touched, so the sparse fork
    /// dump (anvil_state.json) does not hold it but an oMAYC mint/borrow/liquidation reads it.
    /// Values read with `cast storage --block 20834657` / `cast code --block 20834657`.
    function _loadNftMarketState() internal {
        // oMAYC (OErc721Delegator) storage
        vm.store(oMAYC, bytes32(uint256(0x0)), bytes32(uint256(1))); // _notEntered = true
        vm.store(oMAYC, bytes32(uint256(0x5)), bytes32(uint256(uint160(Unitroller)))); // comptroller
        vm.store(oMAYC, bytes32(uint256(0x6)), bytes32(uint256(uint160(OMAYC_IRM)))); // interestRateModel
        vm.store(oMAYC, bytes32(uint256(0x9)), bytes32(uint256(0x1339b9f))); // accrualBlockNumber
        vm.store(oMAYC, bytes32(uint256(0xa)), bytes32(uint256(1e18))); // borrowIndex
        // the interest rate model's code
        vm.etch(OMAYC_IRM, OMAYC_IRM_CODE);
        // Comptroller: xcnSupplyState[oMAYC] (slot 16) and xcnSupplySpeeds[oMAYC] (slot 25)
        vm.store(Unitroller, keccak256(abi.encode(oMAYC, uint256(16))), bytes32(uint256(0x013d5df20000008137c9576f857ac5a3455c1e9abae13b87e5044abaaaaaaaa0)));
        vm.store(Unitroller, keccak256(abi.encode(oMAYC, uint256(25))), bytes32(uint256(0x1817e7db7462ed70)));
        // MAYC: _balances[oMAYC] = 3 (slot 3)
        vm.store(MAYC, keccak256(abi.encode(oMAYC, uint256(3))), bytes32(uint256(3)));
    }

    /// alice supplies MAYC #1 to oMAYC and borrows 99% of her borrowing power in ETH from oETH.
    function _openNftPosition(address alice) internal returns (uint256 borrowWei) {
        _loadNftMarketState();
        IOnyxComptroller comptroller = IOnyxComptroller(Unitroller);
        // Give alice MAYC #1 (OZ ERC721: _owners at slot 2, _balances at slot 3; the sparse fork
        // state does not hold real NFT ownership).
        vm.store(MAYC, keccak256(abi.encode(MAYC_ID, uint256(2))), bytes32(uint256(uint160(alice))));
        vm.store(MAYC, keccak256(abi.encode(alice, uint256(3))), bytes32(uint256(1)));
        // ERC721Enumerable: _ownedTokens[alice][0] = MAYC_ID (slot 6), _ownedTokensIndex[MAYC_ID] = 0 (slot 7)
        vm.store(MAYC, keccak256(abi.encode(uint256(0), keccak256(abi.encode(alice, uint256(6))))), bytes32(MAYC_ID));
        vm.store(MAYC, keccak256(abi.encode(MAYC_ID, uint256(7))), bytes32(0));
        assertEq(IERC721Min(MAYC).ownerOf(MAYC_ID), alice);

        address[] memory mkts = new address[](1);
        mkts[0] = oMAYC;
        vm.startPrank(alice);
        IERC721Min(MAYC).approve(oMAYC, MAYC_ID);
        assertEq(IOnyxMarket(oMAYC).mint(MAYC_ID), 0, "oMAYC mint");
        comptroller.enterMarkets(mkts);
        (, uint256 liq,) = comptroller.getAccountLiquidity(alice);
        uint256 ethPrice = IOnyxOracle(comptroller.oracle()).getUnderlyingPrice(oETH);
        borrowWei = liq * 1e18 / ethPrice * 99 / 100;
        assertEq(IOnyxMarket(oETH).borrow(borrowWei), 0, "alice borrows ETH");
        vm.stopPrank();
        assertEq(alice.balance, borrowWei);
    }

    /// The MAYC price drops 30%: the position is underwater.
    function _dropMaycPrice(address alice) internal {
        IOnyxComptroller comptroller = IOnyxComptroller(Unitroller);
        address oracle = comptroller.oracle();
        uint256 maycPrice = IOnyxOracle(oracle).getUnderlyingPrice(oMAYC);
        vm.mockCall(oracle, abi.encodeCall(IOnyxOracle.getUnderlyingPrice, (oMAYC)), abi.encode(maycPrice * 70 / 100));
        (,, uint256 shortfall) = comptroller.getAccountLiquidity(alice);
        assertGt(shortfall, 0, "alice in shortfall");
    }

    /// The patch keeps honest NFT liquidations working: with real, listed markets (oETH repay,
    /// oMAYC collateral) a liquidator repays an underwater loan, receives the MAYC, and the
    /// borrower is paid the extra repay as oETH.
    function test_patched_honestNftLiquidationStillWorks() public {
        _applyPatch();
        address alice = makeAddr("alice"); // borrower
        address bob = makeAddr("bob"); // liquidator
        (bool ethListed,,) = IOnyxComptroller(Unitroller).markets(oETH);
        (bool maycListed,,) = IOnyxComptroller(Unitroller).markets(oMAYC);
        assertTrue(ethListed && maycListed, "both markets are listed");

        uint256 borrowed = _openNftPosition(alice);
        _dropMaycPrice(alice);

        // bob repays alice's whole ETH debt plus the extra for the remaining collateral value.
        uint256 debt = IOnyxMarket(oETH).borrowBalanceCurrent(alice);
        uint256 extra = INFTLiquidation(NFTLiquidationProxy).getSingleTokenExtraRepayAmount(payable(alice), oMAYC, oETH, debt);
        vm.deal(bob, debt + extra);
        uint256 aliceOEthBefore = IOnyxMarket(oETH).balanceOf(alice);

        vm.prank(bob);
        INFTLiquidation(NFTLiquidationProxy).liquidateWithSingleRepay{value: debt + extra}(payable(alice), oMAYC, oETH, debt + extra);

        emit log_named_decimal_uint("honest: alice borrowed (ETH)", borrowed, 18);
        emit log_named_decimal_uint("honest: debt repaid (ETH)", debt, 18);
        emit log_named_decimal_uint("honest: extra repay (ETH)", extra, 18);
        emit log_named_uint("honest: alice oETH received", IOnyxMarket(oETH).balanceOf(alice) - aliceOEthBefore);
        assertEq(IERC721Min(MAYC).ownerOf(MAYC_ID), bob, "liquidator receives the NFT");
        assertEq(IOnyxMarket(oMAYC).balanceOf(alice), 0, "collateral seized");
        assertEq(IOnyxMarket(oETH).borrowBalanceCurrent(alice), 0, "alice's debt is repaid");
        assertEq(bob.balance, 0, "bob paid the repay amount");
        assertGt(IOnyxMarket(oETH).balanceOf(alice), aliceOEthBefore, "alice gets the extra as oETH");
        assertEq(INFTLiquidation(NFTLiquidationProxy).extraRepayAmount(), 0, "extraRepayAmount reset");
    }

    /// A listed repay market with an unlisted (fake) collateral is refused too.
    function test_patched_unlistedCollateralRejected() public {
        _applyPatch();
        address fakeCollateral = address(new Fake_oTokenCollateral());
        vm.mockCall(Unitroller, abi.encodeWithSignature("getAccountLiquidity(address)", attacker), abi.encode(0, 0, 1));
        vm.prank(attacker);
        vm.expectRevert(bytes("market not listed"));
        INFTLiquidation(NFTLiquidationProxy).liquidateWithSingleRepay(payable(attacker), fakeCollateral, oVUSD, 1);
    }
}
