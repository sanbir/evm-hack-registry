// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {USM_FUM_Exploit} from "./USM_FUM_exp.sol";

// Patch verification for the USM / FUM (Aug 2026) fund/defund drain.
//
// The fix (patch/fix.diff): USM._fundFum() keeps sliding bidAskAdjustment by the fund's
// adjGrowthFactor but no longer multiplies the stored mid ethUsdPrice by it. The mid is
// what values the outstanding USM inside ethBuffer(); inflating it erased the USM
// liability and handed the USM holders' ETH backing to FUM, i.e. to the flash funder
// who had just minted >99% of the FUM supply.
//
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/contracts/USM.sol) compiled with the on-chain contract's exact compiler
// settings, immutables carried over. It is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-08-USM_FUM_exp --match-path test/USM_FUM_patch.sol -vv

interface IUSMPatched {
    function fund(address to, uint256 minFumOut) external payable returns (uint256 fumOut);
    function defund(address payable to, uint256 fumToBurn, uint256 minEthOut) external returns (uint256 ethOut);
    function mint(address to, uint256 minUsmOut) external payable returns (uint256 usmOut);
    function burn(address payable to, uint256 usmToBurn, uint256 minEthOut) external returns (uint256 ethOut);
    function ethPool() external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function fumTotalSupply() external view returns (uint256);
    function latestPrice() external view returns (uint256);
    function bidAskAdjustment() external view returns (uint256);
}

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
}

contract USM_FUM_PatchTest is Test {
    uint256 constant FORK_BLOCK = 25_716_149;
    address constant ATTACKER = 0xb92b2E47680c89DA8f951B8963ef469f461a50Fc;
    IUSMPatched constant USM = IUSMPatched(0x2a7FFf44C19f39468064ab5e5c304De01D591675);
    IERC20Min constant FUM = IERC20Min(0x86729873e3b88DE2Ab85CA292D6d6D69D548eDF3);
    IERC20Min constant WETH = IERC20Min(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    string constant PATCHED_RUNTIME = "patch/runtime/0x2a7fff44c19f39468064ab5e5c304de01d591675.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(address(USM), "USM");
        vm.label(address(FUM), "FUM");
        vm.label(ATTACKER, "Attacker EOA");
    }

    function _applyPatch() internal {
        vm.etch(address(USM), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _deployExploit() internal returns (USM_FUM_Exploit exploit) {
        exploit = new USM_FUM_Exploit(ATTACKER);
        vm.label(address(exploit), "USM_FUM_Exploit");
    }

    /// Control: on the original code the same attack drains ~70.83 ETH from the pool.
    function test_vulnerable_exploitDrainsEthPool() public {
        USM_FUM_Exploit exploit = _deployExploit();
        uint256 poolBefore = USM.ethPool();
        uint256 midBefore = USM.latestPrice();

        vm.prank(ATTACKER);
        exploit.attack();

        uint256 profit = WETH.balanceOf(ATTACKER);
        emit log_named_decimal_uint("vulnerable: attacker WETH profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: ethPool drained", poolBefore - USM.ethPool(), 18);
        emit log_named_decimal_uint("vulnerable: mid before", midBefore, 18);
        emit log_named_decimal_uint("vulnerable: mid after", USM.latestPrice(), 18);
        assertGt(profit, 70 ether, "vulnerable USM should be drained");
        assertGt(poolBefore - USM.ethPool(), 70 ether, "pool loses > 70 ETH");
    }

    /// Patched: with the mid left at the oracle price after the fund, the minted FUM no longer
    /// carries the USM holders' backing. The (unpatched) defunds still slide the mid down, which
    /// raises the USM claim on the pool; the last chunk would push the debt ratio over 80% and
    /// reverts, the whole flash-loan transaction unwinds and the pool keeps every wei.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        USM_FUM_Exploit exploit = _deployExploit();
        uint256 poolBefore = USM.ethPool();
        uint256 fumSupplyBefore = USM.fumTotalSupply();
        uint256 usmSupplyBefore = USM.totalSupply();
        uint256 midBefore = USM.latestPrice();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("Debt ratio > max"));
        exploit.attack();

        emit log_named_decimal_uint("patched: ethPool before", poolBefore, 18);
        emit log_named_decimal_uint("patched: ethPool after", USM.ethPool(), 18);
        assertEq(USM.ethPool(), poolBefore, "pool keeps its ETH");
        assertEq(USM.fumTotalSupply(), fumSupplyBefore, "FUM supply unchanged");
        assertEq(USM.totalSupply(), usmSupplyBefore, "USM supply unchanged");
        assertEq(USM.latestPrice(), midBefore, "mid unchanged");
        assertEq(WETH.balanceOf(ATTACKER), 0, "attacker gets nothing");
    }

    /// The flash-sized fund itself still works on the patched code and leaves the mid at the
    /// oracle price, but the minted FUM is now worth LESS than the ETH deposited. defund() is
    /// unpatched and still slides the mid down by its shrink factor, so over the 64 chunks the
    /// mid falls far below the oracle price; that raises the USM claim on the pool until the
    /// 80% debt-ratio guard stops the last chunk. The ETH back plus the leftover FUM's share of
    /// the buffer (valued at the oracle mid, the most favourable valuation) stays below ethIn.
    function test_patched_flashSizedRoundTripLosesEth() public {
        _applyPatch();
        uint256 ethIn = 11_579_978_354_608_392_803_524; // the attack's flash amount
        address whale = makeAddr("whale");
        vm.deal(whale, ethIn);
        uint256 midBefore = USM.latestPrice();
        uint256 poolBefore = USM.ethPool();

        vm.startPrank(whale);
        uint256 fumOut = USM.fund{value: ethIn}(whale, 0);
        assertEq(USM.latestPrice(), midBefore, "fund leaves the mid where the oracle put it");
        assertGt(USM.bidAskAdjustment(), 1e18, "price impact still recorded in bidAskAdjustment");
        uint256 chunk = fumOut / 64;
        uint256 done;
        for (uint256 i = 0; i < 64; i++) {
            uint256 amt = (i == 63) ? FUM.balanceOf(whale) : chunk;
            try USM.defund(payable(whale), amt, 0) {
                done++;
                if (done >= 55) {
                    emit log_named_uint("patched round trip: defund #", done);
                    emit log_named_decimal_uint("  mid after it (USD)", USM.latestPrice(), 18);
                    emit log_named_decimal_uint("  ethPool after it", USM.ethPool(), 18);
                }
            } catch Error(string memory reason) {
                assertEq(reason, "Debt ratio > max", "only the debt-ratio guard stops a defund");
                break;
            }
        }
        vm.stopPrank();

        // The unpatched defund mid-slide has dragged the stored mid below the oracle price.
        uint256 midAfter = USM.latestPrice();
        assertLt(midAfter, midBefore, "defunds still slide the mid down");

        // What the whale's leftover FUM is worth: its share of the ETH buffer. Valued at the
        // oracle mid (midBefore) - the depressed post-loop mid would understate it.
        uint256 buffer = USM.ethPool() - (USM.totalSupply() * 1e18) / midBefore;
        uint256 leftoverValue = (buffer * FUM.balanceOf(whale)) / USM.fumTotalSupply();
        uint256 bufferAtMidAfter = USM.ethPool() - (USM.totalSupply() * 1e18) / midAfter;
        uint256 leftoverAtMidAfter = (bufferAtMidAfter * FUM.balanceOf(whale)) / USM.fumTotalSupply();

        emit log_named_decimal_uint("patched round trip: ETH in", ethIn, 18);
        emit log_named_uint("patched round trip: defunds that succeeded", done);
        emit log_named_decimal_uint("patched round trip: ETH back", whale.balance, 18);
        emit log_named_decimal_uint("patched round trip: mid before (oracle)", midBefore, 18);
        emit log_named_decimal_uint("patched round trip: mid after the defunds", midAfter, 18);
        emit log_named_decimal_uint("patched round trip: ethPool after", USM.ethPool(), 18);
        emit log_named_decimal_uint("patched round trip: whale FUM share (wad)", (FUM.balanceOf(whale) * 1e18) / USM.fumTotalSupply(), 18);
        emit log_named_decimal_uint("patched round trip: leftover FUM value at oracle mid", leftoverValue, 18);
        emit log_named_decimal_uint("patched round trip: leftover FUM value at post-loop mid", leftoverAtMidAfter, 18);
        emit log_named_decimal_uint("patched round trip: shortfall (ETH back only)", ethIn - whale.balance, 18);
        emit log_named_decimal_uint("patched round trip: shortfall incl. leftover FUM", ethIn - whale.balance - leftoverValue, 18);
        assertLt(whale.balance + leftoverValue, ethIn, "no profit from fund -> defund");
        assertGe(USM.ethPool(), poolBefore, "pool not drained");
    }

    /// Honest users: a normal-sized fund mints FUM at about the FUM price, the mid stays at
    /// the oracle price, and the FUM can be redeemed; mint/burn of USM still work.
    function test_patched_honestFundDefundMintBurnStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        vm.deal(alice, 10 ether);
        uint256 midBefore = USM.latestPrice();

        vm.startPrank(alice);
        uint256 fumOut = USM.fund{value: 1 ether}(alice, 0);
        assertGt(fumOut, 0, "fund mints FUM");
        assertEq(FUM.balanceOf(alice), fumOut);
        assertEq(USM.latestPrice(), midBefore, "mid unchanged by fund");

        uint256 ethBack = USM.defund(payable(alice), fumOut, 0);
        assertGt(ethBack, 0.9 ether, "defund returns most of the ETH");
        assertLt(ethBack, 1 ether, "and charges a fee");

        uint256 usmOut = USM.mint{value: 1 ether}(alice, 0);
        assertGt(usmOut, 0, "mint works");
        uint256 burnBack = USM.burn(payable(alice), usmOut, 0);
        assertGt(burnBack, 0.9 ether, "burn returns most of the ETH");
        vm.stopPrank();

        emit log_named_decimal_uint("honest: FUM for 1 ETH", fumOut, 18);
        emit log_named_decimal_uint("honest: ETH back from defund", ethBack, 18);
        emit log_named_decimal_uint("honest: USM for 1 ETH", usmOut, 18);
        emit log_named_decimal_uint("honest: ETH back from burn", burnBack, 18);
    }
}
