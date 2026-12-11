// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {
    IndexCoopExchangeIssuanceTOCTOUExploit,
    EXCHANGE_ISSUANCE,
    BASIC_ISSUANCE,
    SET_CREATOR,
    WETH_TOKEN,
    LINK_TOKEN,
    UNI_TOKEN,
    AAVE_TOKEN,
    ATTACKER,
    FORK_BLOCK
} from "./IndexCoopExchangeIssuanceTOCTOU_exp.sol";
import "../src/HistoricalAttackPayloads.sol";

// Patch verification for the Index Coop ExchangeIssuance TOCTOU drain (Jul 2026).
//
// The fix (patch/fix.diff): ExchangeIssuance records the component amounts its quote is
// based on before it swaps, measures its own balances around basicIssuanceModule.issue(),
// and reverts if the issue changed the SetToken's component list or pulled more of any
// component than quoted (a manager pre-issue hook inflating positionMultiplier). The
// patched runtime in patch/runtime/<address>.hex is the patched source compiled with the
// on-chain contract's exact compiler settings, immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the code the EVM Playground runs in
// "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-07-IndexCoopExchangeIssuanceTOCTOU_exp --match-path test/IndexCoopExchangeIssuanceTOCTOU_patch.sol -vv

interface IERC20P {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
}

interface ISetTokenCreatorP {
    function create(
        address[] memory components,
        int256[] memory units,
        address[] memory modules,
        address manager,
        string memory name,
        string memory symbol
    ) external returns (address);
}

interface IBasicIssuanceModuleP {
    function initialize(address setToken, address preIssueHook) external;
    function redeem(address setToken, uint256 quantity, address to) external;
}

interface IExchangeIssuanceP {
    function approveSetToken(address setToken) external;
    function issueSetForExactETH(address setToken, uint256 minSetReceive) external payable returns (uint256);
    function issueExactSetFromETH(address setToken, uint256 amountSetToken) external payable returns (uint256);
}

contract IndexCoopExchangeIssuanceTOCTOUPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xc8c85a3b4d03fb3451e7248ff94f780c92f884fd.hex";
    IExchangeIssuanceP constant EI = IExchangeIssuanceP(EXCHANGE_ISSUANCE);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(EXCHANGE_ISSUANCE, "ExchangeIssuance");
        vm.label(BASIC_ISSUANCE, "BasicIssuanceModule");
    }

    function _applyPatch() internal {
        vm.etch(EXCHANGE_ISSUANCE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _calls() internal pure returns (bytes[] memory calls) {
        calls = new bytes[](7);
        calls[0] = HistoricalAttackPayloads.init();
        calls[1] = HistoricalAttackPayloads.exp1();
        calls[2] = HistoricalAttackPayloads.mid1();
        calls[3] = HistoricalAttackPayloads.exp2();
        calls[4] = HistoricalAttackPayloads.mid2();
        calls[5] = HistoricalAttackPayloads.exp3();
        calls[6] = HistoricalAttackPayloads.sell();
    }

    function _eiBalances() internal view returns (uint256 link, uint256 uni, uint256 aave) {
        link = IERC20P(LINK_TOKEN).balanceOf(EXCHANGE_ISSUANCE);
        uni = IERC20P(UNI_TOKEN).balanceOf(EXCHANGE_ISSUANCE);
        aave = IERC20P(AAVE_TOKEN).balanceOf(EXCHANGE_ISSUANCE);
    }

    function _logBalances(string memory tag, uint256 link, uint256 uni, uint256 aave) internal {
        emit log_named_decimal_uint(string.concat(tag, " EI LINK"), link, 18);
        emit log_named_decimal_uint(string.concat(tag, " EI UNI"), uni, 18);
        emit log_named_decimal_uint(string.concat(tag, " EI AAVE"), aave, 18);
    }

    /// Control: the unpatched ExchangeIssuance loses its residual inventory.
    function test_vulnerable_exploitDrainsResidualInventory() public {
        vm.deal(ATTACKER, 5 ether);
        (uint256 linkBefore, uint256 uniBefore, uint256 aaveBefore) = _eiBalances();
        _logBalances("before:", linkBefore, uniBefore, aaveBefore);

        IndexCoopExchangeIssuanceTOCTOUExploit exploit = new IndexCoopExchangeIssuanceTOCTOUExploit(ATTACKER);
        vm.prank(ATTACKER);
        exploit.attack(HistoricalAttackPayloads.create(), _calls());

        (uint256 linkAfter, uint256 uniAfter, uint256 aaveAfter) = _eiBalances();
        _logBalances("vulnerable after:", linkAfter, uniAfter, aaveAfter);
        assertLt(linkAfter, linkBefore / 10, "EI LINK should be drained");
        assertLt(uniAfter, uniBefore / 10, "EI UNI should be drained");
    }

    /// Patched: the same attack reverts in issueSetForExactToken and EI keeps its inventory.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        vm.deal(ATTACKER, 5 ether);
        (uint256 linkBefore, uint256 uniBefore, uint256 aaveBefore) = _eiBalances();

        IndexCoopExchangeIssuanceTOCTOUExploit exploit = new IndexCoopExchangeIssuanceTOCTOUExploit(ATTACKER);
        bytes memory createCode = HistoricalAttackPayloads.create();
        bytes[] memory calls = _calls();
        vm.prank(ATTACKER);
        vm.expectRevert(bytes("ExchangeIssuance: SET_CHANGED_DURING_ISSUE"));
        exploit.attack(createCode, calls);

        (uint256 linkAfter, uint256 uniAfter, uint256 aaveAfter) = _eiBalances();
        _logBalances("patched after:", linkAfter, uniAfter, aaveAfter);
        assertEq(linkAfter, linkBefore, "EI LINK unchanged");
        assertEq(uniAfter, uniBefore, "EI UNI unchanged");
        assertEq(aaveAfter, aaveBefore, "EI AAVE unchanged");
    }

    /// Creates an honest LINK/UNI SetToken (no issuance hook) managed by this test.
    function _honestSet() internal returns (address set) {
        address[] memory components = new address[](2);
        components[0] = LINK_TOKEN;
        components[1] = UNI_TOKEN;
        int256[] memory units = new int256[](2);
        units[0] = 1e18; // 1 LINK per set
        units[1] = 1e18; // 1 UNI per set
        address[] memory modules = new address[](1);
        modules[0] = BASIC_ISSUANCE;
        set = ISetTokenCreatorP(SET_CREATOR).create(components, units, modules, address(this), "Honest", "HNST");
        IBasicIssuanceModuleP(BASIC_ISSUANCE).initialize(set, address(0));
        EI.approveSetToken(set);
        vm.label(set, "HonestSet");
    }

    /// The patch keeps ExchangeIssuance working for an honest Set: both issue paths still
    /// turn ETH into Set tokens, EI's residual inventory is untouched, and the Set is fully
    /// backed (redeeming returns the components).
    function test_patched_honestIssueStillWorks() public {
        _applyPatch();
        address set = _honestSet();
        (uint256 linkBefore, uint256 uniBefore,) = _eiBalances();

        address alice = makeAddr("alice");
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        uint256 issued = EI.issueSetForExactETH{value: 0.1 ether}(set, 0);
        emit log_named_decimal_uint("alice set issued for 0.1 ETH", issued, 18);
        assertGt(issued, 0, "set issued");
        assertEq(IERC20P(set).balanceOf(alice), issued, "alice holds the set");
        assertEq(IERC20P(LINK_TOKEN).balanceOf(set), issued, "set backed by 1 LINK per set");

        (uint256 linkMid, uint256 uniMid,) = _eiBalances();
        assertGe(linkMid, linkBefore, "EI LINK inventory not spent");
        assertGe(uniMid, uniBefore, "EI UNI inventory not spent");

        // issueExactSetFromETH goes through the same checked issue path.
        vm.prank(alice);
        uint256 refund = EI.issueExactSetFromETH{value: 0.5 ether}(set, 1e18);
        assertEq(IERC20P(set).balanceOf(alice), issued + 1e18, "exact set issued");
        emit log_named_decimal_uint("issueExactSetFromETH refund", refund, 18);

        // The issued Set is fully backed: redeeming it returns the components.
        vm.prank(alice);
        IBasicIssuanceModuleP(BASIC_ISSUANCE).redeem(set, 1e18, alice);
        assertEq(IERC20P(LINK_TOKEN).balanceOf(alice), 1e18, "redeem returned 1 LINK");
        assertEq(IERC20P(UNI_TOKEN).balanceOf(alice), 1e18, "redeem returned 1 UNI");
    }
}
