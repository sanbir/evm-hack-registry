// SPDX-License-Identifier: MIT
pragma solidity 0.8.17;

import "forge-std/Test.sol";
import "../src/reserve/target/p1/AssetRegistry.sol";
import "../patch/src/src/reserve/target/p1/BasketHandler.sol";
import "../src/reserve/target/p1/mixins/BasketLib.sol";
import "../src/reserve/target/interfaces/IMain.sol";
import "../src/reserve/target/interfaces/IAsset.sol";
import "../src/reserve/target/libraries/Fixed.sol";
import "../src/reserve/target/poc/PoCEnv.sol";
import "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

// Compiles the patched playground exploit (it imports the patched BasketHandlerP1).
import "../patch/src/test/27331-h-01-custom-redemption-might-revert-if-old-assets-were-unreg.sol";

/// @notice Deploys Exploit from the Playground attacker at nonce 0, so BasketLibP1's
///         CREATE2 lands on the address BasketHandlerP1 is linked to.
contract ExploitDeployer {
    function deploy() external returns (Exploit e) {
        e = new Exploit();
    }
}

/// @notice Same governance sequence as the control, against the patched BasketHandlerP1.
///         The control is test_customRedemption_bricked_after_old_asset_unregistered.
contract ReserveH01PatchTest is Test {
    AssetRegistryP1 internal assetRegistry;
    BasketHandlerP1 internal basketHandler;

    MiniERC20 internal usdc;
    MiniERC20 internal usdt;
    MiniERC20 internal dai;
    MiniCollateral internal collUSDC;
    MiniCollateral internal collUSDT;
    MiniCollateral internal collDAI;

    bytes32 internal constant USD = bytes32("USD");
    address internal constant BASKET_LIB = 0x8a6A5771513Da286B191417a57BAeb151F5D3320;

    uint256 internal constant USDC_90 = 900_000;
    uint256 internal constant USDT_05 = 50_000;
    uint256 internal constant DAI_05 = 0.05e18;
    uint256 internal constant DAI_90 = 0.9e18;
    uint256 internal constant USDC_10 = 100_000;
    uint256 internal constant USDC_50 = 500_000;
    uint256 internal constant DAI_475 = 0.475e18;

    function setUp() public {
        vm.etch(BASKET_LIB, type(BasketLibP1).runtimeCode);

        PoCMain main = new PoCMain();
        PoCBackingManager backingManager = new PoCBackingManager();

        usdc = new MiniERC20("USD Coin", "USDC", 6);
        usdt = new MiniERC20("Tether", "USDT", 6);
        dai = new MiniERC20("Dai", "DAI", 18);
        collUSDC = new MiniCollateral(usdc, USD);
        collUSDT = new MiniCollateral(usdt, USD);
        collDAI = new MiniCollateral(dai, USD);

        AssetRegistryP1 arImpl = new AssetRegistryP1();
        assetRegistry = AssetRegistryP1(address(new ERC1967Proxy(address(arImpl), "")));
        BasketHandlerP1 bhImpl = new BasketHandlerP1();
        basketHandler = BasketHandlerP1(address(new ERC1967Proxy(address(bhImpl), "")));

        main.setComponents(
            IAssetRegistry(address(assetRegistry)),
            IBackingManager(address(backingManager)),
            IBasketHandler(address(basketHandler)),
            IERC20(address(0xDEAD01)),
            IRToken(address(0xDEAD02)),
            IStRSR(address(0xDEAD03))
        );

        IAsset[] memory assets = new IAsset[](3);
        assets[0] = IAsset(address(collUSDC));
        assets[1] = IAsset(address(collUSDT));
        assets[2] = IAsset(address(collDAI));
        assetRegistry.init(IMain(address(main)), assets);
        basketHandler.init(IMain(address(main)), 60);
    }

    function _prime(IERC20[] memory erc20s, uint192[] memory weights) internal {
        basketHandler.setPrimeBasket(erc20s, weights);
        basketHandler.refreshBasket();
    }

    function _threeAssetBasket() internal {
        IERC20[] memory e3 = new IERC20[](3);
        e3[0] = IERC20(address(usdc));
        e3[1] = IERC20(address(usdt));
        e3[2] = IERC20(address(dai));
        uint192[] memory w3 = new uint192[](3);
        w3[0] = 0.9e18;
        w3[1] = 0.05e18;
        w3[2] = 0.05e18;
        _prime(e3, w3);
    }

    function _twoAssetBasket() internal {
        IERC20[] memory e2 = new IERC20[](2);
        e2[0] = IERC20(address(dai));
        e2[1] = IERC20(address(usdc));
        uint192[] memory w2 = new uint192[](2);
        w2[0] = 0.9e18;
        w2[1] = 0.1e18;
        _prime(e2, w2);
    }

    function _quoteNonce(uint48 nonce_) internal view returns (address[] memory erc20s, uint256[] memory qtys) {
        uint48[] memory nonces = new uint48[](1);
        nonces[0] = nonce_;
        uint192[] memory portions = new uint192[](1);
        portions[0] = 1e18;
        return basketHandler.quoteCustomRedemption(nonces, portions, 1e18);
    }

    function _assertEqQuote(
        address[] memory a,
        uint256[] memory aq,
        address[] memory b,
        uint256[] memory bq
    ) internal pure {
        assertEq(a.length, b.length, "quote length");
        assertEq(aq.length, bq.length, "qty length");
        for (uint256 i = 0; i < a.length; ++i) {
            assertEq(a[i], b[i], "erc20");
            assertEq(aq[i], bq[i], "quantity");
        }
    }

    /// The control's sequence. After USDT is unregistered, nonce 1 still quotes USDC and DAI
    /// at the same quantities, and the current basket still matches quote().
    function test_patched_exploitBlocked() public {
        _threeAssetBasket();
        assertEq(basketHandler.nonce(), 1, "historical basket nonce");
        assertEq(assetRegistry.size(), 3, "registry has 3 assets");

        (address[] memory before, uint256[] memory beforeQty) = _quoteNonce(1);
        assertEq(before.length, 3, "custom redemption returns the 3 backing assets");
        assertEq(before[0], address(usdc));
        assertEq(before[1], address(usdt));
        assertEq(before[2], address(dai));
        assertEq(beforeQty[0], USDC_90, "0.9 USDC");
        assertEq(beforeQty[1], USDT_05, "0.05 USDT");
        assertEq(beforeQty[2], DAI_05, "0.05 DAI");

        (address[] memory qErc20s, uint256[] memory qQtys) = basketHandler.quote(1e18, FLOOR);
        _assertEqQuote(before, beforeQty, qErc20s, qQtys);

        _twoAssetBasket();
        assertEq(basketHandler.nonce(), 2, "second basket nonce");
        assetRegistry.unregister(IAsset(address(collUSDT)));
        assertEq(assetRegistry.size(), 2, "registry now has 2 assets");

        (address[] memory hist, uint256[] memory histQty) = _quoteNonce(1);
        assertEq(hist.length, 2, "unregistered USDT is omitted");
        assertEq(hist[0], address(usdc));
        assertEq(hist[1], address(dai));
        assertEq(histQty[0], USDC_90, "USDC quantity unchanged");
        assertEq(histQty[1], DAI_05, "DAI quantity unchanged");

        (address[] memory cur, uint256[] memory curQty) = _quoteNonce(2);
        assertEq(cur.length, 2, "current basket");
        assertEq(cur[0], address(dai));
        assertEq(cur[1], address(usdc));
        assertEq(curQty[0], DAI_90, "0.9 DAI");
        assertEq(curQty[1], USDC_10, "0.1 USDC");
        (qErc20s, qQtys) = basketHandler.quote(1e18, FLOOR);
        _assertEqQuote(cur, curQty, qErc20s, qQtys);

        emit log_named_uint("nonce1 USDC after unregister", histQty[0]);
        emit log_named_uint("nonce1 DAI after unregister ", histQty[1]);
        emit log_named_uint("nonce2 DAI                ", curQty[0]);
        emit log_named_uint("nonce2 USDC               ", curQty[1]);
    }

    /// Half of basket 1 and half of basket 2. USDT is skipped; USDC and DAI weights add.
    function test_patched_mixedPortionsSkipUnregistered() public {
        _threeAssetBasket();
        _twoAssetBasket();
        assetRegistry.unregister(IAsset(address(collUSDT)));

        uint48[] memory nonces = new uint48[](2);
        nonces[0] = 1;
        nonces[1] = 2;
        uint192[] memory portions = new uint192[](2);
        portions[0] = 0.5e18;
        portions[1] = 0.5e18;
        (address[] memory erc20s, uint256[] memory qtys) = basketHandler.quoteCustomRedemption(nonces, portions, 1e18);

        assertEq(erc20s.length, 2, "USDT omitted from the mix");
        assertEq(erc20s[0], address(usdc));
        assertEq(erc20s[1], address(dai));
        // 0.5 * 0.9 USDC + 0.5 * 0.1 USDC = 0.5 USDC; 0.5 * 0.05 DAI + 0.5 * 0.9 DAI = 0.475 DAI.
        assertEq(qtys[0], USDC_50, "mixed USDC");
        assertEq(qtys[1], DAI_475, "mixed DAI");

        emit log_named_uint("mixed USDC", qtys[0]);
        emit log_named_uint("mixed DAI ", qtys[1]);
    }
}

/// @notice The recorded Playground attack. run() no longer proves a revert, and a direct
///         quote of the historical basket still returns the registered collateral.
contract ReserveH01PlaygroundPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    uint256 internal constant USDC_90 = 900_000;
    uint256 internal constant USDT_05 = 50_000;
    uint256 internal constant DAI_05 = 0.05e18;

    function _deploy() internal returns (Exploit ex) {
        vm.etch(ATTACKER, type(ExploitDeployer).runtimeCode);
        vm.setNonceUnsafe(ATTACKER, 0);
        ex = ExploitDeployer(ATTACKER).deploy();
    }

    function _quote(BasketHandlerP1 bh, uint48 nonce_)
        internal
        view
        returns (address[] memory erc20s, uint256[] memory qtys)
    {
        uint48[] memory nonces = new uint48[](1);
        nonces[0] = nonce_;
        uint192[] memory portions = new uint192[](1);
        portions[0] = 1e18;
        return bh.quoteCustomRedemption(nonces, portions, 1e18);
    }

    function test_patched_playgroundRunReverts() public {
        Exploit ex = _deploy();
        BasketHandlerP1 bh = ex.basketHandler();
        AssetRegistryP1 ar = ex.assetRegistry();

        assertEq(ar.size(), 3, "constructor leaves 3 assets registered");
        assertEq(bh.nonce(), 2, "constructor recorded both baskets");

        (address[] memory before, uint256[] memory beforeQty) = _quote(bh, 1);
        assertEq(before.length, 3, "historical quote works before unregister");
        assertEq(before[0], address(ex.usdc()));
        assertEq(before[1], address(ex.usdt()));
        assertEq(before[2], address(ex.dai()));
        assertEq(beforeQty[0], USDC_90);
        assertEq(beforeQty[1], USDT_05);
        assertEq(beforeQty[2], DAI_05);

        vm.expectRevert(bytes("DoS not demonstrated"));
        ex.run();

        assertEq(ar.size(), 3, "reverted run rolls the unregister back");
        assertEq(ex.assetsReturnedBefore(), 0, "proof flag rolled back");
        assertFalse(ex.redemptionBricked(), "brick flag rolled back");

        ar.unregister(IAsset(address(ex.collUSDT())));
        assertEq(ar.size(), 2, "direct unregister shrinks the registry");

        (address[] memory hist, uint256[] memory histQty) = _quote(bh, 1);
        assertEq(hist.length, 2, "historical quote no longer reverts");
        assertEq(hist[0], address(ex.usdc()));
        assertEq(hist[1], address(ex.dai()));
        assertEq(histQty[0], USDC_90, "USDC quantity unchanged");
        assertEq(histQty[1], DAI_05, "DAI quantity unchanged");

        emit log_named_uint("playground nonce1 USDC", histQty[0]);
        emit log_named_uint("playground nonce1 DAI ", histQty[1]);
    }
}
