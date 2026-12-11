// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.16;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {CozyFinanceExploit, ICozySet, IUMATrigger} from "./CozyFinance_exp.sol";

// Patch verification for the Cozy Finance v2 UMATrigger exploit (Optimism, Sep 2026).
//
// The fix (patch/fix.diff): an undisputed UMA YES no longer triggers the market by itself.
// UMATrigger.priceSettled leaves the market FROZEN on an AFFIRMATIVE answer, and only the
// Cozy owner (manager.owner()) can move it on with confirmAffirmativeAnswer(true) (TRIGGERED,
// pays the settlement reward as before) or confirmAffirmativeAnswer(false) (back to ACTIVE,
// query resubmitted, as after a NO answer).
//
// patch/runtime/<address>.hex is the patched source (patch/src/UMATrigger.sol) compiled with
// the on-chain contract's exact compiler settings, immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground runs
// in "Patched" mode. Both attacked triggers (market 5 and market 0) run the same source.
//
// Run: _shared/run_poc.sh 2026-09-CozyFinance_exp --match-path test/CozyFinance_patch.sol -vv

interface IUMATriggerPatched {
    function confirmAffirmativeAnswer(bool eventHappened) external returns (uint8);
    function manager() external view returns (address);
}

interface ICozyManager {
    function owner() external view returns (address);
}

contract CozyFinancePatchTest is Test {
    address internal constant ATTACKER = 0x003FE7359A4E03C85Ac2f521eC699ED84C7c5ccB;
    ICozySet internal constant SET = ICozySet(0x17705474203F7ff7ba8a940c433AB43D1F58E249);
    IERC20 internal constant USDC = IERC20(0x7F5c764cBc14f9669B88837ca1490cCa17c31607);
    address internal constant TRIGGER1 = 0xeB6613FAC35fED17c276e3FE45D67Da67685f1eF; // market 5
    address internal constant TRIGGER2 = 0xaCD105FEEa362D5c27CAAbA0B45F53D91B92dE27; // market 0

    string internal constant PATCHED_RUNTIME_1 = "patch/runtime/0xeb6613fac35fed17c276e3fe45d67da67685f1ef.hex";
    string internal constant PATCHED_RUNTIME_2 = "patch/runtime/0xacd105feea362d5c27caaba0b45f53d91b92de27.hex";

    uint16[2] internal MARKET_IDS = [uint16(5), uint16(0)];
    uint256[2] internal PROTECTION = [uint256(96_596_967_870), uint256(65_715_735_793)];

    uint8 internal constant ACTIVE = 0;
    uint8 internal constant FROZEN = 1;
    uint8 internal constant TRIGGERED = 2;

    CozyFinanceExploit internal exploit;

    function setUp() public {
        // Same fork block as test/CozyFinance_exp.sol (parent block of TX1).
        vm.createSelectFork("optimism", 156_364_034);
        exploit = new CozyFinanceExploit(ATTACKER);
        deal(address(USDC), address(exploit), 10_000e6);
        vm.label(address(SET), "CozySet");
        vm.label(TRIGGER1, "UMATrigger(market5)");
        vm.label(TRIGGER2, "UMATrigger(market0)");
        vm.label(address(exploit), "Exploit");
    }

    function _applyPatch() internal {
        vm.etch(TRIGGER1, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME_1))));
        vm.etch(TRIGGER2, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME_2))));
    }

    function _cozyOwner() internal view returns (address) {
        return ICozyManager(IUMATriggerPatched(TRIGGER1).manager()).owner();
    }

    /// TX1 of the attack: buy CPT covering the whole reserve, propose YES on both triggers,
    /// then let the 5-day liveness pass undisputed.
    function _tx1AndWait() internal {
        vm.prank(ATTACKER, ATTACKER);
        exploit.buyAndPropose(MARKET_IDS, PROTECTION);
        assertEq(IUMATrigger(TRIGGER1).state(), FROZEN, "trigger1 FROZEN after YES proposal");
        assertEq(IUMATrigger(TRIGGER2).state(), FROZEN, "trigger2 FROZEN after YES proposal");
        vm.warp(block.timestamp + IUMATrigger(TRIGGER1).proposalDisputeWindow() + 1);
    }

    /// Control: on the original triggers the same attack drains the Set.
    function test_vulnerable_exploitDrainsSet() public {
        uint256 setBefore = USDC.balanceOf(address(SET));
        uint256 attackerBefore = USDC.balanceOf(ATTACKER);
        _tx1AndWait();
        vm.prank(ATTACKER, ATTACKER);
        exploit.settleAndDrain(MARKET_IDS);

        assertEq(IUMATrigger(TRIGGER1).state(), TRIGGERED, "trigger1 TRIGGERED");
        assertEq(IUMATrigger(TRIGGER2).state(), TRIGGERED, "trigger2 TRIGGERED");
        uint256 drained = setBefore - USDC.balanceOf(address(SET));
        emit log_named_decimal_uint("vulnerable: Set USDC.e drained", drained, 6);
        emit log_named_decimal_uint("vulnerable: attacker EOA USDC.e gained", USDC.balanceOf(ATTACKER) - attackerBefore, 6);
        assertGt(drained, 150_000e6, "vulnerable Set is drained");
    }

    /// The patched triggers: the undisputed fake YES settles, but the markets stay FROZEN and
    /// claim() reverts, so the Set keeps its reserve.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 setBefore = USDC.balanceOf(address(SET));
        uint256 attackerBefore = USDC.balanceOf(ATTACKER); // the EOA already holds 7,520.68 USDC.e
        _tx1AndWait();
        uint256 setAfterTx1 = USDC.balanceOf(address(SET)); // reserve + premiums the attacker paid

        // Same TX2 call as the PoC: settle both requests, then claim. The claim reverts.
        vm.prank(ATTACKER, ATTACKER);
        vm.expectRevert(abi.encodeWithSignature("InvalidState()"));
        exploit.settleAndDrain(MARKET_IDS);

        // Settling alone (anyone may do it) does not trigger anything either.
        IUMATrigger(TRIGGER1).runProgrammaticCheck();
        IUMATrigger(TRIGGER2).runProgrammaticCheck();
        assertEq(IUMATrigger(TRIGGER1).state(), FROZEN, "trigger1 stays FROZEN after the YES settles");
        assertEq(IUMATrigger(TRIGGER2).state(), FROZEN, "trigger2 stays FROZEN after the YES settles");

        // ...and the attacker cannot confirm its own answer.
        vm.prank(ATTACKER);
        vm.expectRevert(abi.encodeWithSignature("Unauthorized()"));
        IUMATriggerPatched(TRIGGER1).confirmAffirmativeAnswer(true);

        // The attacker's CPT is not redeemable while the market is FROZEN.
        IERC20 cpt = IERC20(SET.markets(5).ptoken);
        uint256 cptBal = cpt.balanceOf(address(exploit));
        vm.prank(address(exploit));
        vm.expectRevert(abi.encodeWithSignature("InvalidState()"));
        SET.claim(5, cptBal, address(exploit), address(exploit));

        emit log_named_decimal_uint("patched: Set USDC.e before attack", setBefore, 6);
        emit log_named_decimal_uint("patched: Set USDC.e after attack", USDC.balanceOf(address(SET)), 6);
        emit log_named_decimal_uint("patched: attacker EOA USDC.e before", attackerBefore, 6);
        emit log_named_decimal_uint("patched: attacker EOA USDC.e after", USDC.balanceOf(ATTACKER), 6);
        assertEq(USDC.balanceOf(address(SET)), setAfterTx1, "Set reserve untouched by TX2");
        assertGe(USDC.balanceOf(address(SET)), setBefore, "Set keeps its reserve (plus premiums)");
        assertEq(USDC.balanceOf(ATTACKER), attackerBefore, "attacker receives nothing");
    }

    /// A real event still pays out: once the YES has settled and the Cozy owner confirms it,
    /// the markets trigger and protection holders claim as before.
    function test_patched_confirmedEventStillPaysOut() public {
        _applyPatch();
        _tx1AndWait();

        // Confirming before the answer has settled is refused.
        address owner_ = _cozyOwner();
        vm.prank(owner_);
        vm.expectRevert(abi.encodeWithSignature("Unsettleable()"));
        IUMATriggerPatched(TRIGGER1).confirmAffirmativeAnswer(true);

        IUMATrigger(TRIGGER1).runProgrammaticCheck();
        IUMATrigger(TRIGGER2).runProgrammaticCheck();

        vm.startPrank(owner_);
        IUMATriggerPatched(TRIGGER1).confirmAffirmativeAnswer(true);
        IUMATriggerPatched(TRIGGER2).confirmAffirmativeAnswer(true);
        vm.stopPrank();
        assertEq(IUMATrigger(TRIGGER1).state(), TRIGGERED, "trigger1 TRIGGERED after confirmation");
        assertEq(IUMATrigger(TRIGGER2).state(), TRIGGERED, "trigger2 TRIGGERED after confirmation");
        assertEq(SET.markets(5).state, TRIGGERED, "Set market 5 TRIGGERED");

        uint256 setBefore = USDC.balanceOf(address(SET));
        vm.prank(ATTACKER, ATTACKER);
        exploit.settleAndDrain(MARKET_IDS); // here: an honest protection holder claiming
        uint256 paid = setBefore - USDC.balanceOf(address(SET));
        emit log_named_decimal_uint("patched+confirmed: protection paid out", paid, 6);
        assertGt(paid, 150_000e6, "confirmed protection is paid out");
    }

    /// A false YES is rejected by the owner: the markets return to ACTIVE, the query is
    /// resubmitted, and the stale CPT cannot be claimed.
    function test_patched_rejectedYesReactivatesMarkets() public {
        _applyPatch();
        _tx1AndWait();
        IUMATrigger(TRIGGER1).runProgrammaticCheck();
        uint256 oldRequest = IUMATrigger(TRIGGER1).requestTimestamp();

        vm.prank(_cozyOwner());
        IUMATriggerPatched(TRIGGER1).confirmAffirmativeAnswer(false);

        assertEq(IUMATrigger(TRIGGER1).state(), ACTIVE, "trigger1 back to ACTIVE");
        assertEq(SET.markets(5).state, ACTIVE, "Set market 5 back to ACTIVE");
        assertEq(IUMATrigger(TRIGGER1).requestTimestamp(), block.timestamp, "query resubmitted");
        assertGt(IUMATrigger(TRIGGER1).requestTimestamp(), oldRequest, "new request");

        IERC20 cpt = IERC20(SET.markets(5).ptoken);
        uint256 cptBal = cpt.balanceOf(address(exploit));
        vm.prank(address(exploit));
        vm.expectRevert();
        SET.claim(5, cptBal, address(exploit), address(exploit));
    }
}
