// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./AmpKashi_exp.sol";

// Patch verification for the Kashi AMP/USDC pair (April 2025).
//
// The fix (patch/fix.diff): the `solvent` modifier and the end of cook() call
// updateExchangeRate() (via _updateExchangeRateIfBorrower()) before _isSolvent() when the
// caller has debt, as liquidate() already does, instead of trusting the cached exchangeRate.
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain master contract's exact compiler settings, immutables carried
// over; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the
// EVM Playground runs in "Patched" mode. The pair (0x63d4...) is a minimal proxy that
// delegatecalls the master (0x2cba...), so the master is what gets etched.
//
// The sparse fork state (anvil_state.json) never captured the oracle path, because the
// original borrow() never calls it. _installOracleState() installs the REAL code and storage
// that updateExchangeRate() reads at block 22,217,307 (same values as patch.json's
// extraCodeOverrides / storageOverrides, which the Playground applies): ChainlinkOracleV2,
// the Chainlink USDC/USD and AMP/USD proxies and the USDC/USD aggregator. The AMP/USD proxy
// points at address(0) (feed deprecated at block 16,493,699), so oracle.get() reverts.
//
// Run offline: _shared/run_poc.sh 2025-04-AmpKashi_exp --match-path test/AmpKashi_patch.sol -vv

interface IKashiPairFull {
    function exchangeRate() external view returns (uint256);
    function userBorrowPart(address) external view returns (uint256);
    function userCollateralShare(address) external view returns (uint256);
    function totalBorrow() external view returns (uint128 elastic, uint128 base);
    function addCollateral(address to, bool skim, uint256 share) external;
    function removeCollateral(address to, uint256 share) external;
    function borrow(address to, uint256 amount) external returns (uint256 part, uint256 share);
    function repay(address to, bool skim, uint256 part) external returns (uint256 amount);
}

interface IBentoBoxFull {
    function balanceOf(address token, address user) external view returns (uint256);
    function toAmount(address token, uint256 share, bool roundUp) external view returns (uint256);
}

interface IChainlinkLatest {
    function latestAnswer() external view returns (int256);
}

contract AmpKashiPatchTest is Test {
    address constant MASTER = 0x2cBA6Ab6574646Badc84F0544d05059e57a5dc42; // KashiPairMediumRiskV1
    address constant ORACLE = 0x00632CFe43d8F9f8E6cD0d39Ffa3D4fa7ec73CFB; // ChainlinkOracleV2
    address constant USDC_USD_FEED = 0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6;
    address constant USDC_USD_AGGREGATOR = 0xc9E1a09622afdB659913fefE800fEaE5DBbFe9d7;
    address constant AMP_USD_FEED = 0x8797ABc4641dE76342b8acE9C63e3301DC35e3d8;
    string constant PATCHED_RUNTIME = "patch/runtime/0x2cba6ab6574646badc84f0544d05059e57a5dc42.hex";

    IKashiPairFull constant PAIR = IKashiPairFull(KASHI_PAIR);
    IBentoBoxFull constant BENTO = IBentoBoxFull(BENTOBOX);
    IERC20 constant usdc = IERC20(USDC_TOKEN);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 22_217_307);
        _installOracleState();
        vm.label(KASHI_PAIR, "Kashi AMP/USDC pair");
        vm.label(MASTER, "KashiPairMediumRiskV1 (master)");
        vm.label(ORACLE, "ChainlinkOracleV2");
        vm.label(USDC_USD_FEED, "Chainlink USDC/USD");
        vm.label(AMP_USD_FEED, "Chainlink AMP/USD (deprecated)");
    }

    function _etchFile(address who, string memory file) internal {
        vm.etch(who, vm.parseBytes(vm.trim(vm.readFile(file))));
    }

    /// Real on-chain code + storage at block 22,217,307 that the sparse dump lacks.
    function _installOracleState() internal {
        _etchFile(ORACLE, "patch/codeoverride/0x00632cfe43d8f9f8e6cd0d39ffa3d4fa7ec73cfb.hex");
        _etchFile(USDC_USD_FEED, "patch/codeoverride/0x8fffffd4afb6115b954bd326cbe7b4ba576818f6.hex");
        _etchFile(USDC_USD_AGGREGATOR, "patch/codeoverride/0xc9e1a09622afdb659913fefe800feae5dbbfe9d7.hex");
        _etchFile(AMP_USD_FEED, "patch/codeoverride/0x8797abc4641de76342b8ace9c63e3301dc35e3d8.hex");
        // pair: oracle (slot 9), oracleData (slot 10: 96 bytes = abi.encode(USDC/USD, AMP/USD, 1e6))
        bytes32 od = keccak256(abi.encode(uint256(10)));
        vm.store(KASHI_PAIR, bytes32(uint256(9)), bytes32(uint256(uint160(ORACLE))));
        vm.store(KASHI_PAIR, bytes32(uint256(10)), bytes32(uint256(0xc1)));
        vm.store(KASHI_PAIR, od, bytes32(uint256(uint160(USDC_USD_FEED))));
        vm.store(KASHI_PAIR, bytes32(uint256(od) + 1), bytes32(uint256(uint160(AMP_USD_FEED))));
        vm.store(KASHI_PAIR, bytes32(uint256(od) + 2), bytes32(uint256(1e6)));
        // USDC/USD proxy: currentPhase (phaseId 3, aggregator 0xc9e1...)
        vm.store(USDC_USD_FEED, bytes32(uint256(2)), bytes32(uint256(0xc9e1a09622afdb659913fefe800feae5dbbfe9d70003)));
        // USDC/USD aggregator: access list entry for the proxy, hot vars, latest transmission
        vm.store(
            USDC_USD_AGGREGATOR,
            0xf8ad5150ff7987f0464cd848559b538152a0a36ed83b24aa0c11a5e92599ffd7,
            bytes32(uint256(1))
        );
        vm.store(
            USDC_USD_AGGREGATOR,
            bytes32(uint256(0xb)),
            0x0000000017931549c7ca038c4d310000004b00000bb80000011d000213dc0305
        );
        vm.store(
            USDC_USD_AGGREGATOR,
            0xf3e2ba2d596b7e62c911429e9b59b938016c644a62d5ce494c8d6943b67fbe69,
            0x67f3862f67f3861f000000000000000000000000000000000000000005f5c6b2
        );
        // AMP/USD proxy: currentPhase (phaseId 2, aggregator address(0): deprecated)
        vm.store(AMP_USD_FEED, bytes32(uint256(2)), bytes32(uint256(2)));
    }

    function _applyPatch() internal {
        _etchFile(MASTER, PATCHED_RUNTIME);
    }

    /// Hypothetical: the AMP/USD feed alive at the price the attacker actually paid
    /// (7,091.76 USDC for 2,073,541 AMP = ~$0.0034, 8 decimals).
    function _mockLiveAmpFeed() internal {
        vm.mockCall(AMP_USD_FEED, abi.encodeWithSelector(IChainlinkLatest.latestAnswer.selector), abi.encode(int256(340_000)));
    }

    /// The anvil state already has a stub (code 0x00) at the test's CREATE address 0x5615...b72f
    /// (the original testExploit() hits CreateCollision), so deploy the same exploit with CREATE2.
    function _deployExploit() internal returns (AmpKashiExploit) {
        return new AmpKashiExploit{salt: bytes32(uint256(0xA3))}();
    }

    function _pairUsdcShares() internal view returns (uint256) {
        return BENTO.balanceOf(USDC_TOKEN, KASHI_PAIR);
    }

    /// Control: the unpatched pair lends 7,664 USDC against the stale rate (same attack, same block).
    function test_vulnerable_borrowAgainstStaleRate() public {
        uint256 attackerBefore = usdc.balanceOf(ATTACKER);
        uint256 pairBefore = _pairUsdcShares();
        AmpKashiExploit exploit = _deployExploit();
        exploit.attack();
        uint256 profit = usdc.balanceOf(ATTACKER) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: cached exchangeRate", PAIR.exchangeRate(), 18);
        emit log_named_decimal_uint("vulnerable: attacker profit (USDC)", profit, 6);
        emit log_named_decimal_uint("vulnerable: pair USDC shares lent out", pairBefore - _pairUsdcShares(), 6);
        assertGt(profit, 572_000_000, "unpatched pair should lend against the stale rate");
    }

    /// The patched pair: the same attack reverts in the solvency check, nothing is lent.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 attackerBefore = usdc.balanceOf(ATTACKER);
        uint256 pairBefore = _pairUsdcShares();
        uint256 rateBefore = PAIR.exchangeRate();
        (uint128 borrowElasticBefore,) = PAIR.totalBorrow();

        AmpKashiExploit exploit = _deployExploit();
        vm.expectRevert(bytes("")); // oracle.get() -> deprecated AMP/USD proxy (aggregator address(0))
        exploit.attack();

        (uint128 borrowElasticAfter,) = PAIR.totalBorrow();
        emit log_named_decimal_uint("patched: attacker USDC change", usdc.balanceOf(ATTACKER) - attackerBefore, 6);
        emit log_named_decimal_uint("patched: pair USDC shares", _pairUsdcShares(), 6);
        assertEq(usdc.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
        assertEq(_pairUsdcShares(), pairBefore, "pair keeps its USDC");
        assertEq(borrowElasticAfter, borrowElasticBefore, "no new debt");
        assertEq(PAIR.exchangeRate(), rateBefore, "rate untouched");
        assertEq(PAIR.userBorrowPart(address(exploit)), 0);
    }

    /// Hypothetical live feed: the patched check prices the attack at the fresh rate and refuses
    /// it (insolvent), while an honest borrow within 75% LTV of the fresh value still works,
    /// as does a partial repayment.
    function test_patched_borrowPricedAtLiveOracle() public {
        _applyPatch();
        _mockLiveAmpFeed();

        // 1. The same attack, now priced at ~$0.0034 instead of the cached ~$0.00496.
        uint256 attackerBefore = usdc.balanceOf(ATTACKER);
        AmpKashiExploit exploit = _deployExploit();
        vm.expectRevert(bytes("KashiPair: user insolvent"));
        exploit.attack();
        assertEq(usdc.balanceOf(ATTACKER), attackerBefore, "attack still blocked with a live feed");

        // 2. An honest borrower: 1 WETH of AMP as collateral.
        address user = makeAddr("honestBorrower");
        uint256 collateralShare = _depositAmpCollateral(user, 1 ether);
        uint256 collateralAmount = BENTO.toAmount(AMP_TOKEN, collateralShare, false);

        // max borrow (incl. the 0.05% opening fee) at the FRESH rate, 75% collateralization
        uint256 freshRate = 1e36 * uint256(IChainlinkLatest(USDC_USD_FEED).latestAnswer()) / 340_000 / 1e6;
        uint256 maxBorrow = collateralAmount * 1e13 * 75_000 / freshRate;
        emit log_named_decimal_uint("live feed: cached exchangeRate", PAIR.exchangeRate(), 18);
        emit log_named_decimal_uint("live feed: fresh exchangeRate", freshRate, 18);
        emit log_named_decimal_uint("live feed: honest max borrow (USDC)", maxBorrow, 6);

        vm.startPrank(user);
        uint256 tooMuch = maxBorrow * 101 / 100;
        vm.expectRevert(bytes("KashiPair: user insolvent"));
        PAIR.borrow(user, tooMuch);

        uint256 amount = maxBorrow * 60 / 100;
        (uint256 part, uint256 share) = PAIR.borrow(user, amount);
        assertGt(part, 0);
        assertEq(PAIR.exchangeRate(), freshRate, "borrow stored the fresh rate");
        assertEq(BENTO.balanceOf(USDC_TOKEN, user), share, "borrowed USDC credited in BentoBox");

        // Partial repayment from the borrowed shares works.
        PAIR.repay(user, false, part / 2);
        assertEq(PAIR.userBorrowPart(user), part - part / 2);
        vm.stopPrank();
        emit log_named_decimal_uint("live feed: honest borrow (USDC)", amount, 6);
    }

    /// With the real (deprecated) feed: a debt-free user can still post and withdraw collateral
    /// (the refresh is skipped without debt), but cannot borrow without a price.
    function test_patched_debtFreeCollateralStillWithdrawable() public {
        _applyPatch();
        address user = makeAddr("collateralOnly");
        uint256 collateralShare = _depositAmpCollateral(user, 0.5 ether);

        vm.startPrank(user);
        vm.expectRevert(bytes(""));
        PAIR.borrow(user, 1e6);

        PAIR.removeCollateral(user, collateralShare);
        vm.stopPrank();
        assertEq(PAIR.userCollateralShare(user), 0);
        assertEq(BENTO.balanceOf(AMP_TOKEN, user), collateralShare, "collateral back in the user's BentoBox balance");
        emit log_named_decimal_uint("dead feed: collateral withdrawn (AMP)", collateralShare, 18);
    }

    function _depositAmpCollateral(address user, uint256 wethIn) internal returns (uint256 share) {
        deal(WETH_TOKEN, user, wethIn);
        vm.startPrank(user);
        IERC20(WETH_TOKEN).approve(UNISWAP_V2_ROUTER, type(uint256).max);
        address[] memory path = new address[](2);
        path[0] = WETH_TOKEN;
        path[1] = AMP_TOKEN;
        IUniV2SwapRouter(UNISWAP_V2_ROUTER).swapExactTokensForTokens(wethIn, 0, path, user, type(uint256).max);
        IERC20(AMP_TOKEN).approve(BENTOBOX, type(uint256).max);
        IBentoBoxV1(BENTOBOX).setMasterContractApproval(user, MASTER, true, 0, bytes32(0), bytes32(0));
        (, share) = IBentoBoxV1(BENTOBOX).deposit(
            IERC20(AMP_TOKEN), user, user, IERC20(AMP_TOKEN).balanceOf(user), 0
        );
        PAIR.addCollateral(user, false, share);
        vm.stopPrank();
        assertEq(PAIR.userCollateralShare(user), share);
    }
}
