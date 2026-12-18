// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {
    BaseBebopSettlementAttack,
    SETTLEMENT,
    USDC_HOLDER,
    USDC_TOKEN,
    VICTIM,
    VICTIM_TOKEN,
    USDC_AMOUNT,
    VICTIM_TOKEN_AMOUNT
} from "./BaseBebopSettlement_exp.sol";

// Patch verification for the Bebop JamSettlement interaction drain (Base, Aug 2025).
//
// The fix (patch/fix.diff): JamInteraction.runInteractions / runInteractionsM refuse an
// interaction whose calldata starts with the transferFrom(address,address,uint256) selector,
// so interactions (and hooks), which run with the settlement as msg.sender, can no longer spend
// an allowance someone granted to the settlement contract. User tokens still come in through
// JamBalanceManager. The patched runtime in patch/runtime/<address>.hex is the patched source
// compiled with the on-chain contract's exact compiler settings, immutables carried over; it is
// built by crypto-training's scripts/build-poc-patch.mjs and is the code the EVM Playground runs
// in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-08-BaseBebopSettlement_exp -vv

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
    function transferFrom(address, address, uint256) external returns (bool);
}

/// JamSettlement's real ABI (src/libraries/JamOrder.sol, JamInteraction.sol, JamHooks.sol).
interface IJamSettlement {
    struct JamOrder {
        address taker;
        address receiver;
        uint256 expiry;
        uint256 exclusivityDeadline;
        uint256 nonce;
        address executor;
        uint256 partnerInfo;
        address[] sellTokens;
        address[] buyTokens;
        uint256[] sellAmounts;
        uint256[] buyAmounts;
        bool usingPermit2;
    }

    struct Interaction {
        bool result;
        address to;
        uint256 value;
        bytes data;
    }

    struct HooksDef {
        Interaction[] beforeSettle;
        Interaction[] afterSettle;
    }

    function settle(
        JamOrder calldata order,
        bytes calldata signature,
        Interaction[] calldata interactions,
        bytes memory hooksData,
        address balanceRecipient
    ) external payable;

    function balanceManager() external view returns (address);
}

/// A market maker the solver routes through: it is paid in USDC and delivers uXRP to the settlement.
contract MarketMaker {
    function deliver(address token, address to, uint256 amount) external {
        IToken(token).transfer(to, amount);
    }
}

contract BaseBebopSettlementPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xbeb0b0623f66be8ce162ebdfa2ec543a522f4ea6.hex";
    bytes4 constant TRANSFER_FROM_NOT_ALLOWED = bytes4(keccak256("TransferFromNotAllowed()"));
    // The fork state already has code at this test contract's first CREATE address (the original
    // test hits CreateCollision in setUp), so contracts are deployed with CREATE2.
    bytes32 constant SALT = keccak256("BaseBebopSettlement_patch");

    IToken constant USDC = IToken(USDC_TOKEN);
    IToken constant UXRP = IToken(VICTIM_TOKEN);
    IJamSettlement constant JAM = IJamSettlement(SETTLEMENT);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8548", 34_100_255);
        vm.label(SETTLEMENT, "JamSettlement");
        vm.label(USDC_HOLDER, "USDC Holder");
        vm.label(VICTIM, "Victim");
        vm.label(USDC_TOKEN, "USDC");
        vm.label(VICTIM_TOKEN, "uXRP");
    }

    function _applyPatch() internal {
        vm.etch(SETTLEMENT, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the unpatched settlement executes both transferFrom interactions.
    function test_vulnerable_exploitDrainsApprovals() public {
        uint256 holderBefore = USDC.balanceOf(USDC_HOLDER);
        uint256 victimBefore = UXRP.balanceOf(VICTIM);
        BaseBebopSettlementAttack exploit = new BaseBebopSettlementAttack{salt: SALT}();
        exploit.run();
        emit log_named_decimal_uint("vulnerable: exploit USDC", USDC.balanceOf(address(exploit)), 6);
        emit log_named_decimal_uint("vulnerable: exploit uXRP", UXRP.balanceOf(address(exploit)), 18);
        assertEq(USDC.balanceOf(address(exploit)), USDC_AMOUNT, "USDC drained");
        assertEq(UXRP.balanceOf(address(exploit)), VICTIM_TOKEN_AMOUNT, "uXRP drained");
        assertEq(holderBefore - USDC.balanceOf(USDC_HOLDER), USDC_AMOUNT, "USDC holder loss");
        assertEq(victimBefore - UXRP.balanceOf(VICTIM), VICTIM_TOKEN_AMOUNT, "victim loss");
    }

    /// The same attack against the patched settlement reverts and nobody loses anything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 holderBefore = USDC.balanceOf(USDC_HOLDER);
        uint256 victimBefore = UXRP.balanceOf(VICTIM);
        uint256 holderAllowance = USDC.allowance(USDC_HOLDER, SETTLEMENT);
        uint256 victimAllowance = UXRP.allowance(VICTIM, SETTLEMENT);
        emit log_named_decimal_uint("holder USDC allowance to settlement", holderAllowance, 6);
        emit log_named_decimal_uint("victim uXRP allowance to settlement", victimAllowance, 18);
        assertGe(holderAllowance, USDC_AMOUNT, "the holder's allowance is still live");
        assertGe(victimAllowance, VICTIM_TOKEN_AMOUNT, "the victim's allowance is still live");

        BaseBebopSettlementAttack exploit = new BaseBebopSettlementAttack{salt: SALT}();
        vm.expectRevert(TRANSFER_FROM_NOT_ALLOWED);
        exploit.run();

        assertEq(USDC.balanceOf(address(exploit)), 0, "no USDC for the attacker");
        assertEq(UXRP.balanceOf(address(exploit)), 0, "no uXRP for the attacker");
        assertEq(USDC.balanceOf(USDC_HOLDER), holderBefore, "USDC holder keeps its balance");
        assertEq(UXRP.balanceOf(VICTIM), victimBefore, "victim keeps its balance");
        emit log_named_decimal_uint("patched: USDC holder balance", USDC.balanceOf(USDC_HOLDER), 6);
        emit log_named_decimal_uint("patched: victim uXRP balance", UXRP.balanceOf(VICTIM), 18);
    }

    /// Hooks run through runInteractionsM and are just as caller-controlled: they are blocked too.
    function test_patched_hookTransferFromBlocked() public {
        _applyPatch();
        address attacker = makeAddr("attacker");
        IJamSettlement.Interaction[] memory before = new IJamSettlement.Interaction[](1);
        before[0] = IJamSettlement.Interaction({
            result: false,
            to: USDC_TOKEN,
            value: 0,
            data: abi.encodeCall(IToken.transferFrom, (USDC_HOLDER, attacker, USDC_AMOUNT))
        });
        bytes memory hooksData =
            abi.encode(IJamSettlement.HooksDef(before, new IJamSettlement.Interaction[](0)));
        IJamSettlement.JamOrder memory order = _order(attacker, attacker, 7, new address[](0), new uint256[](0),
            new address[](0), new uint256[](0));

        uint256 holderBefore = USDC.balanceOf(USDC_HOLDER);
        vm.prank(attacker);
        vm.expectRevert(TRANSFER_FROM_NOT_ALLOWED);
        JAM.settle(order, "", new IJamSettlement.Interaction[](0), hooksData, attacker);
        assertEq(USDC.balanceOf(USDC_HOLDER), holderBefore, "hook could not pull USDC");
        assertEq(USDC.balanceOf(attacker), 0);
    }

    /// An honest swap still settles: the taker's USDC comes in through JamBalanceManager, the
    /// solver's interactions pay a market maker with `transfer` and have it deliver uXRP, and the
    /// settlement pays the uXRP to the taker.
    function test_patched_swapThroughBalanceManagerStillWorks() public {
        _applyPatch();
        address alice = makeAddr("alice");
        MarketMaker mm = new MarketMaker{salt: SALT}();
        uint256 sellAmount = 100e6; // 100 USDC
        uint256 buyAmount = 1e18; // 1 uXRP
        vm.prank(USDC_HOLDER);
        USDC.transfer(alice, sellAmount);
        vm.prank(VICTIM);
        UXRP.transfer(address(mm), buyAmount);

        address balanceManager = JAM.balanceManager();
        vm.prank(alice);
        USDC.approve(balanceManager, sellAmount);

        address[] memory sellTokens = new address[](1);
        sellTokens[0] = USDC_TOKEN;
        uint256[] memory sellAmounts = new uint256[](1);
        sellAmounts[0] = sellAmount;
        address[] memory buyTokens = new address[](1);
        buyTokens[0] = VICTIM_TOKEN;
        uint256[] memory buyAmounts = new uint256[](1);
        buyAmounts[0] = buyAmount;
        IJamSettlement.JamOrder memory order = _order(alice, alice, 1, sellTokens, sellAmounts, buyTokens, buyAmounts);

        IJamSettlement.Interaction[] memory interactions = new IJamSettlement.Interaction[](2);
        interactions[0] = IJamSettlement.Interaction({
            result: true,
            to: USDC_TOKEN,
            value: 0,
            data: abi.encodeCall(IToken.transfer, (address(mm), sellAmount))
        });
        interactions[1] = IJamSettlement.Interaction({
            result: true,
            to: address(mm),
            value: 0,
            data: abi.encodeCall(MarketMaker.deliver, (VICTIM_TOKEN, SETTLEMENT, buyAmount))
        });

        uint256 jamUsdcBefore = USDC.balanceOf(SETTLEMENT);
        vm.prank(alice); // the taker settles her own order (no signature needed)
        JAM.settle(order, "", interactions, "", SETTLEMENT);

        assertEq(USDC.balanceOf(alice), 0, "alice sold her USDC");
        assertEq(UXRP.balanceOf(alice), buyAmount, "alice received the uXRP");
        assertEq(USDC.balanceOf(address(mm)), sellAmount, "market maker was paid");
        assertEq(USDC.balanceOf(SETTLEMENT), jamUsdcBefore, "settlement keeps nothing");
        emit log_named_decimal_uint("patched swap: alice uXRP", UXRP.balanceOf(alice), 18);
        emit log_named_decimal_uint("patched swap: market maker USDC", USDC.balanceOf(address(mm)), 6);
    }

    function _order(
        address taker,
        address receiver,
        uint256 nonce,
        address[] memory sellTokens,
        uint256[] memory sellAmounts,
        address[] memory buyTokens,
        uint256[] memory buyAmounts
    ) internal view returns (IJamSettlement.JamOrder memory order) {
        order.taker = taker;
        order.receiver = receiver;
        order.expiry = block.timestamp + 60;
        order.nonce = nonce;
        order.executor = taker;
        order.sellTokens = sellTokens;
        order.buyTokens = buyTokens;
        order.sellAmounts = sellAmounts;
        order.buyAmounts = buyAmounts;
    }
}
