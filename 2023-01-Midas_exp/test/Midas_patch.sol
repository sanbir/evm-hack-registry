// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {ContractTest as MidasAttack} from "./Midas_exp.sol";

// Patch verification for the Midas Capital (Jan 2023) Curve LP oracle read-only reentrancy.
//
// The fix (patch/fix.diff): CurveLpTokenPriceOracleNoRegistry._price() takes the pool's stored
// `virtual_price` (Curve V2 crypto pools keep it updated after every completed operation) instead
// of get_virtual_price(), which those pools compute from the stored D and the live LP totalSupply.
// Pools without a stored virtual price (stable pools) still use get_virtual_price().
//
// The oracle implementation 0x3803527d… (behind the proxy 0xaCF3E1C6…) is not verified on
// Polygonscan; its source is Midas's public repository file, which recompiles byte-for-byte to the
// on-chain runtime. patch/build-runtime.py checks that and writes the patched runtime this test etches.
//
// Run: _shared/run_poc.sh 2023-01-Midas_exp -vv   (from the registry root; serves anvil_state.json on :8549)

interface ICErc20Like {
    function mint(uint256 mintAmount) external returns (uint256);
    function borrow(uint256 borrowAmount) external returns (uint256);
    function underlying() external view returns (address);
    function getCash() external view returns (uint256);
    function borrowBalanceStored(address account) external view returns (uint256);
}

interface IUnitrollerLike {
    function enterMarkets(address[] memory cTokens) external returns (uint256[] memory);
    function getAccountLiquidity(address account) external view returns (uint256, uint256, uint256);
}

interface ICurveCryptoPoolLike {
    function add_liquidity(uint256[2] memory amounts, uint256 min_mint_amount) external payable returns (uint256);
    function get_virtual_price() external view returns (uint256);
    function virtual_price() external view returns (uint256);
}

interface IPriceProviderLike {
    function getUnderlyingPrice(address cToken) external view returns (uint256);
}

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

contract MidasPatchTest is Test {
    address constant ORACLE_IMPL = 0x3803527dcd92Ac3e72A0A164Db82734DABa47Fac; // leaf Curve LP oracle implementation
    string constant PATCHED_RUNTIME = "patch/runtime/0x3803527dcd92ac3e72a0a164db82734daba47fac.hex";

    IUnitrollerLike constant UNITROLLER = IUnitrollerLike(0xD265ff7e5487E9DD556a4BB900ccA6D087Eb3AD2);
    ICurveCryptoPoolLike constant CURVE_POOL = ICurveCryptoPoolLike(0xFb6FE7802bA9290ef8b00CA16Af4Bc26eb663a28);
    IPriceProviderLike constant PRICE_PROVIDER = IPriceProviderLike(0xb9e1c2B011f252B9931BBA7fcee418b95b6Bdc31);
    ICErc20Like constant WMATIC_STMATIC = ICErc20Like(0x23F43c1002EEB2b146F286105a9a2FC75Bf770A4);
    ICErc20Like constant FJCHF = ICErc20Like(0x62Bdc203403e7d44b75f357df0897f2e71F607F3);
    ICErc20Like constant FJEUR = ICErc20Like(0xe150e792e0a18C9984a0630f051a607dEe3c265d);
    ICErc20Like constant FJGBP = ICErc20Like(0x7ADf374Fa8b636420D41356b1f714F18228e7ae2);
    ICErc20Like constant FAGEUR = ICErc20Like(0x5aa0197D0d3E05c4aA070dfA2f54Cd67A447173A);
    IERC20Like constant WMATIC = IERC20Like(0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270);
    IERC20Like constant STMATIC_F = IERC20Like(0xe7CEA2F6d7b120174BF3A9Bc98efaF1fF72C997d);

    // anvil_state.json stores every contract's code with 1-210 spurious zero bytes appended (a fork-dump
    // artifact). The Curve Vyper contracts read immutables relative to CODESIZE and revert on it, so the
    // original PoC (test/Midas_exp.sol) fails on the raw dump. The EVM Playground replays this PoC with the
    // corrected code (its `codeOverrides`, each a byte-exact prefix of the dumped code); setUp() applies the
    // same correction. Packed table: 20-byte address + 1-byte number of trailing zero bytes to drop.
    bytes constant DUMP_TRAILING_ZEROS =
        hex"03733f4e008d36f2e37f0080ff1c8df756622e6f0b099a2540848573e94fb1ca0fa420b00acbbc845a020d500b1d8e8ef31e21c99d1db9a6444d3adf127006"
        hex"0faf504bee22af6e92d6697af2eafb9941a1712d011278c74c3b2f8c3bca0089b4e128faf023615ecf0712f407340697ae0b177546e535b91a5be021fbf906"
        hex"172370d5cd63279efa6d502dab29171933a610af0217f73aead876cc4059089ff815eda37052960dfb011802f7fbc8cbe9d23e106ca5bffadb1c95ab0bbd01"
        hex"1d22ae684f479d3da97ca19ffb03e6349d345f240123f43c1002eeb2b146f286105a9a2fc75bf770a4012791bca1f2de4661ed88a30c99a7a9449aa8417403"
        hex"2c901a65071c077c78209b06ab2b5d8ec285ab84012ffbce9099cbed86984286a54e5932414af4b71701310990e8091b5cf083fa55f500f140cfbb95901601"
        hex"31890c2009e79f6540ef210eb491db8cf5119a8e1433edd722deff1b7c7180812d079aa2fc04adae0201357d51124f59836ded84c8a1730d72b749d8bc2309"
        hex"3803527dcd92ac3e72a0a164db82734daba47fac013a58a54c066fdc0f2d55fc9c89f0415c92ebf3c4023cb4ca3c9dc0e02d252098eebb3871ac7a43c54d02"
        hex"3f7f90e0f782e325401f6323ba93e717f519f382073fa147d6309abeb5c1316f7d8a7d8bd023e0cd8001439e6a13a5ce7fdca2cc03bf31fb631b3f5ef15701"
        hex"4a1c3ad6ed28a636ee1751c69071f6be75deb8b8014e3decbb3645551b8a19f0ea1678079fcb33fb4c01506e21a470ff22df5ddab03c0149b3234b4b0d4a01"
        hex"52a1ceb68ee6b7b5d13e0376a1e0e4423a8ce26e01546c79662e028b661dfb4767664d0273184e4dd101553b64567de5392f6b189f6ac89581342dad12f907"
        hex"571ff5b7b346f706aa48d696a9a4a288e9bb4091015801cc76c81d66ff6b329d7f9a22ec7e611854c00159e8e9100cbfcbcbadf86b9279fa61526bbb876501"
        hex"5aa0197d0d3e05c4aa070dfa2f54cd67a447173a015bca7ddf1bcccb2ee8e46c56bfc9d3cdc77262bc125f1fe642060b5b9658c15721ea22e982643c095c03"
        hex"62bdc203403e7d44b75f357df0897f2e71f607f30163a39d35751e8d3e80734bcdc755b2145718385d0165752c54d9102bdfd69d351e1838a1be83c924c601"
        hex"6a8730f54b8c69ab096c43ff217ca0a350726ac7016d80113e533a2c0fe82eabd35f1875dcea89ea97016f2c6d2f10aa87dc24276ffd05d53267c88bae1405"
        hex"72a053fa208eaafa53adb1a1ea6b4b2175b5735e0e73366fe0aa0ded304479862808e02506fe556a980273b49f8ddf5331a703768f021ff6b3f7f5add1a801"
        hex"767058f11800fba6a682e73a6e79ec5eb74fac8c01794a61358d6845594f94dc1db02a252b5b4814ad0179ebf6d2f3724254f290862a5a0f57044885cb5001"
        hex"7adf374fa8b636420d41356b1f714f18228e7ae2017ef2a6a6af8ee090da3a24ea947b3717c4d16d94018123beacb5bca3afa0c9ff71b28549d58cec817601"
        hex"81387c40eb75acb02757c1ae55d5936e78c9ded3028df3aad3a84da6b69a4da8aec3ea40d9091b2ac4018dff5e27ea6b7ac08ebfdf9eb090f32ee9a30fcf01"
        hex"9336da074c4f585a8b59a8c2b77a32b630cde5a10f94dabf4b7c8e49edf2c799357e4ecd5e8c11ce44019633e0749faa6ec6d992265368b88698d6a93ac001"
        hex"97371df4492605486e23da797fa68e55fc38a13f0298125b30e2c3081a7f4625801ca249ecdfc59ea2019b88d07b2354ef5f4579690356818e07371c7bed02"
        hex"a0f330f5fc47ee7a3297dbd6be6fe60cd0346b2601a1219dbe76eecbf7571fed6b020dd9154396b70e01a374094527e1673a86de625aa59517c5de346d3201"
        hex"a5ba6e5ec19a1bf23c857991c857db62b2aa187b01a5e0829caced8ffdd4de3c43696c57f7d7a678ff01a72636cbcaa8f5ff95b2cc47f3cdee83f3294a0b0c"
        hex"a97684ead0e402dc232d5a977953df7ecbab3cdb01ab594600376ec9fd91f8e885dadf0ce036862de002abc000d88f23bb45525e447528dbf656a9d55bf501"
        hex"acf3e1c6f2d6ff12b8aee44413d6834774b3f7a301ad5519b7da3bf018ebdc97d6bad8e5caf6d3aff201b0e1fbd875c223f9e553abd4ecce133490f3356e01"
        hex"b5acc710aede048600e10eedcefdf98d4abf4b1e0db9a6e29fb540c5f1243ef643eb39b0acbc2e68e301b9e1c2b011f252b9931bba7fcee418b95b6bdc3101"
        hex"ba12222222228d8ba445958a75a0704d566bf2c801bb2d00675b775e0f8acd590e08da081b2a36d3a601bd1463f02f61676d53fd183c2b19282bff93d09901"
        hex"c3c7d422809852031b44ab29eec9f1eff2a5875602c6e52a148512c8ecd88ddc4f4e0a0f005c78bf7001c76f762cedf0f78a439727861628e0fdfe1e70c202"
        hex"cc6aa628516bb46391b05b16e5058c877461cc7601cd2fbfc27bed05010c192d4595222e4da5ae6aaa01ce88686553686da562ce7cea497ce749da109f9f04"
        hex"d05e3e715d945b59290df0ae8ef85c1bdb68474401d265ff7e5487e9dd556a4bb900cca6d087eb3ad201dd9185db084f5c4fff3b4f70e7ba62123b81222602"
        hex"df9e4abdbd94107932265319479643d3b05809dc08e0570ddfca69e5e90d83ea04bb33824d3bbe6a850ce0b52e49357fd4daf2c15e02058dce6bc0057db401"
        hex"e150e792e0a18c9984a0630f051a607dee3c265d01e35a879e5efb4f1bb7f70dcf3250f2e19f096bd801e592427a0aece92de3edee1f18e0157c0586156401"
        hex"e5de15a9c9bbedb4f5ec13b131e61245f2983a6912e7cea2f6d7b120174bf3a9bc98efaf1ff72c997d01eaa782fa732fef5a5b127ea70d1b65621671735301"
        hex"ef193a68214ae84d30a9d9a1355c86714cb7bfad01f15f26710c827dde8acba678682f3ce24f2fb56e01f656d243a23a0987329ac6522292f4104a7388e101"
        hex"fb6fe7802ba9290ef8b00ca16af4bc26eb663a2801";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8549", 38_118_347);
        bytes memory t = DUMP_TRAILING_ZEROS;
        for (uint256 i = 0; i < t.length; i += 21) {
            address a;
            uint8 n;
            assembly {
                let w := mload(add(add(t, 32), i))
                a := shr(96, w)
                n := byte(20, w)
            }
            bytes memory code = a.code;
            for (uint256 k = code.length - n; k < code.length; k++) {
                require(code[k] == 0, "trim: non-zero byte");
            }
            assembly {
                mstore(code, sub(mload(code), n))
            }
            vm.etch(a, code);
        }
        vm.label(ORACLE_IMPL, "CurveLpTokenPriceOracleNoRegistry");
        vm.label(address(CURVE_POOL), "curvePool");
    }

    /// The dump already has code at this test contract's first CREATE address (the original run's
    /// LiquidateContract), so the attack contract is deployed with CREATE2.
    function _deployAttacker() internal returns (MidasAttack) {
        return new MidasAttack{salt: bytes32(uint256(0x1d))}();
    }

    function _applyPatch() internal {
        vm.etch(ORACLE_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _marketsCash() internal view returns (uint256[4] memory cash) {
        cash[0] = FJCHF.getCash();
        cash[1] = FJEUR.getCash();
        cash[2] = FJGBP.getCash();
        cash[3] = FAGEUR.getCash();
    }

    /// Control: the original oracle prices the collateral at ~10x mid-withdrawal; the four markets are drained.
    function test_vulnerable_exploitDrainsMarkets() public {
        uint256[4] memory cashBefore = _marketsCash();
        MidasAttack attacker = _deployAttacker();
        attacker.testExploit();
        uint256[4] memory cashAfter = _marketsCash();
        uint256 profit = WMATIC.balanceOf(address(attacker));
        emit log_named_decimal_uint("vulnerable: attacker WMATIC profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: fJCHF cash before", cashBefore[0], 18);
        emit log_named_decimal_uint("vulnerable: fJCHF cash after", cashAfter[0], 18);
        emit log_named_decimal_uint("vulnerable: fJEUR cash before", cashBefore[1], 18);
        emit log_named_decimal_uint("vulnerable: fJEUR cash after", cashAfter[1], 18);
        assertGt(profit, 600_000e18, "vulnerable oracle should let the attack net > 600k WMATIC");
        assertLt(cashAfter[0], cashBefore[0], "fJCHF should lose cash");
        assertLt(cashAfter[1], cashBefore[1], "fJEUR should lose cash");
    }

    /// Same attack, patched oracle: inside the remove_liquidity callback the collateral is still priced at
    /// ~1.002, so the comptroller rejects the fJCHF/fJEUR/fAGEUR borrows (INSUFFICIENT_LIQUIDITY); the attack's
    /// liquidate() step then has no jCHF to fund its helper and the whole transaction reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256[4] memory cashBefore = _marketsCash();
        MidasAttack attacker = _deployAttacker();
        vm.expectRevert(bytes("ERC20: transfer amount exceeds balance"));
        attacker.testExploit();
        uint256[4] memory cashAfter = _marketsCash();
        for (uint256 i; i < 4; i++) {
            assertEq(cashAfter[i], cashBefore[i], "market cash must be unchanged");
        }
        assertEq(WMATIC.balanceOf(address(attacker)), 0, "attacker gains nothing");
        assertEq(FJCHF.borrowBalanceStored(address(attacker)), 0, "no fJCHF debt opened");
        emit log_named_decimal_uint("patched: fJCHF cash (unchanged)", cashAfter[0], 18);
        emit log_named_decimal_uint("patched: fJEUR cash (unchanged)", cashAfter[1], 18);
    }

    /// The patched oracle returns the same price as the original outside a reentrant call.
    function test_patched_priceUnchangedOutsideReentrancy() public {
        uint256 originalPrice = PRICE_PROVIDER.getUnderlyingPrice(address(WMATIC_STMATIC));
        _applyPatch();
        uint256 patchedPrice = PRICE_PROVIDER.getUnderlyingPrice(address(WMATIC_STMATIC));
        emit log_named_decimal_uint("original oracle price (stMATIC-f)", originalPrice, 18);
        emit log_named_decimal_uint("patched oracle price (stMATIC-f)", patchedPrice, 18);
        emit log_named_decimal_uint("pool get_virtual_price()", CURVE_POOL.get_virtual_price(), 18);
        emit log_named_decimal_uint("pool virtual_price (stored)", CURVE_POOL.virtual_price(), 18);
        assertApproxEqRel(patchedPrice, originalPrice, 1e15, "patched price within 0.1% of the original");
    }

    /// An honest user deposits stMATIC-f collateral and borrows jEUR through the patched oracle.
    function test_patched_depositAndBorrowStillWork() public {
        _applyPatch();
        deal(address(WMATIC), address(this), 20_000e18);
        WMATIC.approve(address(CURVE_POOL), type(uint256).max);
        uint256 lp = CURVE_POOL.add_liquidity([uint256(0), uint256(20_000e18)], 0);
        STMATIC_F.approve(address(WMATIC_STMATIC), type(uint256).max);
        assertEq(WMATIC_STMATIC.mint(lp), 0, "mint collateral");
        address[] memory markets = new address[](1);
        markets[0] = address(WMATIC_STMATIC);
        UNITROLLER.enterMarkets(markets);
        (, uint256 liquidity,) = UNITROLLER.getAccountLiquidity(address(this));
        assertGt(liquidity, 0, "collateral gives borrowing power");

        IERC20Like jeur = IERC20Like(FJEUR.underlying());
        uint256 before = jeur.balanceOf(address(this));
        assertEq(FJEUR.borrow(1_000e18), 0, "borrow succeeds");
        assertEq(jeur.balanceOf(address(this)) - before, 1_000e18, "received 1,000 jEUR");
        assertEq(FJEUR.borrowBalanceStored(address(this)), 1_000e18, "debt recorded");
        emit log_named_decimal_uint("honest user: LP minted", lp, 18);
        emit log_named_decimal_uint("honest user: account liquidity (ETH-denominated)", liquidity, 18);
    }
}
