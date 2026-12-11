// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {NotionalExploit, IERC1155Trade, IPortfolios, IEscrow, ICashMarket} from "./NotionalFinance_exp.sol";

// Patch verification for the Notional V1 escrow drain (Sep 2026).
//
// The fix (patch/fix.diff): ExchangeRate._convertToETH / _convertETHTo (inlined into the Escrow
// implementation) cast `balance.abs()` to uint128 with SafeCast.toUint128 instead of a raw
// `uint128(...)`. A debt of exactly 2^128 then reverts the free-collateral check instead of being
// valued at 0 ETH. The patched runtime in patch/runtime/<address>.hex is the patched source
// compiled with the on-chain Escrow implementation's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in
// "Patched" mode. It is etched over the Escrow implementation behind the 0x9abd… proxy.
//
// Run: _shared/run_poc.sh 2026-09-NotionalFinance_exp --match-path test/NotionalFinance_patch.sol -vv

interface IPortfoliosCG {
    struct CashGroup {
        uint32 numMaturities;
        uint32 maturityLength;
        uint32 precision;
        address cashMarket;
        uint16 currency;
    }

    function getCashGroup(uint8 cashGroupId) external view returns (CashGroup memory);
}

interface IEscrowFull {
    function deposit(address token, uint128 amount) external;
    function withdraw(address token, uint128 amount) external;
}

contract NotionalFinancePatchTest is Test {
    address internal constant ATTACKER = 0xDaCC235a494750193695A111D715c2ca12b5Ce38;
    IERC1155Trade internal constant NOTIONAL = IERC1155Trade(0xBbA899578bd3fA3DAa863A340f5600797993eF08);
    address internal constant PORTFOLIOS = 0x0A4721117040ABF319b954aBF13F654505C34920;
    address internal constant ESCROW = 0x9abd0b8868546105F6F48298eaDC1D9c82f7f683; // proxy, holds the tokens
    address internal constant ESCROW_IMPL = 0x8a134e651432A902041643668940C9a9cD270633; // patched logic
    ICashMarket internal constant CASH_MARKET_DAI = ICashMarket(0xfabCDD7c1C3F7b892De64B2B52C4b786c4436Dba);
    IERC20 internal constant DAI = IERC20(0x6B175474E89094C44Da98b954EedeAC495271d0F);
    IERC20 internal constant USDC = IERC20(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);

    uint256 internal constant DAI_STOLEN = 69_257_372_677_950_923_155_658;
    uint256 internal constant USDC_STOLEN = 1_658_524_864_122;
    bytes1 internal constant CASH_RECEIVER = 0xA8; // asset type byte the exploit uses

    uint256 internal constant FORK_BLOCK = 25_900_219;
    uint256 internal constant TX1_TS = 1_788_479_927;
    uint256 internal constant TX2_TS = 1_788_480_095; // after the near maturity 1788480000

    string internal constant PATCHED_RUNTIME = "patch/runtime/0x8a134e651432a902041643668940c9a9cd270633.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(address(NOTIONAL), "Notional1155");
        vm.label(ESCROW, "Escrow");
        vm.label(ESCROW_IMPL, "EscrowImpl");
        vm.label(PORTFOLIOS, "Portfolios");
    }

    function _applyPatch() internal {
        vm.etch(ESCROW_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the original Escrow logic is drained by the PoC's own exploit contract.
    function test_vulnerable_escrowDrained() public {
        uint256 escDai = DAI.balanceOf(ESCROW);
        uint256 escUsdc = USDC.balanceOf(ESCROW);
        uint256 attDai = DAI.balanceOf(ATTACKER);
        uint256 attUsdc = USDC.balanceOf(ATTACKER);

        vm.startPrank(ATTACKER, ATTACKER);
        vm.warp(TX1_TS);
        NotionalExploit exploit = new NotionalExploit();
        exploit.setup();
        vm.warp(TX2_TS);
        exploit.drain(ATTACKER);
        vm.stopPrank();

        emit log_named_decimal_uint("vulnerable: attacker DAI gain", DAI.balanceOf(ATTACKER) - attDai, 18);
        emit log_named_decimal_uint("vulnerable: attacker USDC gain", USDC.balanceOf(ATTACKER) - attUsdc, 6);
        assertEq(DAI.balanceOf(ATTACKER) - attDai, DAI_STOLEN, "DAI drained");
        assertEq(USDC.balanceOf(ATTACKER) - attUsdc, USDC_STOLEN, "USDC drained");
        assertEq(escDai - DAI.balanceOf(ESCROW), DAI_STOLEN, "escrow lost its DAI");
        assertEq(escUsdc - USDC.balanceOf(ESCROW), USDC_STOLEN, "escrow lost its USDC");
    }

    /// Same exploit contract, same two transactions, patched Escrow logic: TX1 reverts on the
    /// checked cast, TX2 has nothing to settle, the escrow keeps every token.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 escDai = DAI.balanceOf(ESCROW);
        uint256 escUsdc = USDC.balanceOf(ESCROW);
        uint256 attDai = DAI.balanceOf(ATTACKER);
        uint256 attUsdc = USDC.balanceOf(ATTACKER);

        vm.startPrank(ATTACKER, ATTACKER);
        vm.warp(TX1_TS);
        NotionalExploit exploit = new NotionalExploit();
        vm.expectRevert(bytes("SafeCast: value doesn't fit in 128 bits"));
        exploit.setup();

        // setup() reverted as a whole: no helpers exist, so the drain call cannot reach Notional.
        assertEq(address(exploit.bHub()), address(0), "no helpers were created");
        vm.warp(TX2_TS);
        vm.expectRevert();
        exploit.drain(ATTACKER);
        vm.stopPrank();

        emit log_named_decimal_uint("patched: escrow DAI", DAI.balanceOf(ESCROW), 18);
        emit log_named_decimal_uint("patched: escrow USDC", USDC.balanceOf(ESCROW), 6);
        assertEq(DAI.balanceOf(ESCROW), escDai, "escrow keeps its DAI");
        assertEq(USDC.balanceOf(ESCROW), escUsdc, "escrow keeps its USDC");
        assertEq(DAI.balanceOf(ATTACKER), attDai, "attacker gains no DAI");
        assertEq(USDC.balanceOf(ATTACKER), attUsdc, "attacker gains no USDC");
    }

    /// The patched conversion still prices ordinary positions: a collateralised payer can mint an
    /// fCash pair, an uncollateralised payer is rejected by the free-collateral check, and after
    /// maturity both sides settle and withdraw the right amounts.
    function test_patched_collateralisedTransferSettlesAndWithdraws() public {
        _applyPatch();
        // Cash group 2 is the DAI market (currency id 1) that the exploit drains.
        IPortfoliosCG.CashGroup memory cg = IPortfoliosCG(PORTFOLIOS).getCashGroup(2);
        assertEq(cg.cashMarket, address(CASH_MARKET_DAI), "cash group 2 is the DAI cash market");
        emit log_named_uint("cash group 2 currency id", cg.currency);

        vm.warp(TX1_TS);
        uint32 near = CASH_MARKET_DAI.getActiveMaturities()[0];
        uint256 id = NOTIONAL.encodeAssetId(2, 0, near, CASH_RECEIVER);

        address alice = makeAddr("alice"); // lender of the fCash claim (payer, posts collateral)
        address bob = makeAddr("bob"); // receiver
        address carol = makeAddr("carol"); // payer without collateral

        deal(address(DAI), alice, 10_000e18);
        vm.startPrank(alice);
        DAI.approve(ESCROW, type(uint256).max);
        IEscrowFull(ESCROW).deposit(address(DAI), 10_000e18);
        vm.stopPrank();

        vm.prank(bob);
        NOTIONAL.setApprovalForAll(alice, true);
        vm.prank(alice);
        NOTIONAL.safeTransferFrom(alice, bob, id, 1_000e18, "");

        int256 fcAlice = IPortfolios(PORTFOLIOS).freeCollateralViewAggregateOnly(alice);
        int256 fcBob = IPortfolios(PORTFOLIOS).freeCollateralViewAggregateOnly(bob);
        emit log_named_int("patched: alice free collateral (ETH wei)", fcAlice);
        emit log_named_int("patched: bob free collateral (ETH wei)", fcBob);
        assertGt(fcAlice, 0, "collateralised payer stays solvent");
        assertGt(fcBob, 0, "receiver claim has positive value");

        // A payer with no collateral is still refused (negative free collateral, error "5").
        vm.prank(bob);
        NOTIONAL.setApprovalForAll(carol, true);
        vm.prank(carol);
        vm.expectRevert(bytes("5"));
        NOTIONAL.safeTransferFrom(carol, bob, id, 1_000e18, "");

        // After maturity: bob withdraws his 1,000 DAI claim, alice the remaining 9,000 DAI.
        vm.warp(TX2_TS);
        vm.prank(bob);
        IEscrowFull(ESCROW).withdraw(address(DAI), 1_000e18);
        assertEq(DAI.balanceOf(bob), 1_000e18, "receiver paid at maturity");

        vm.prank(alice);
        IEscrowFull(ESCROW).withdraw(address(DAI), 9_000e18);
        assertEq(DAI.balanceOf(alice), 9_000e18, "payer gets the rest of her collateral");
    }
}
