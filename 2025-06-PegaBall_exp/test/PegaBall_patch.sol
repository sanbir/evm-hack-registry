// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {PegaBallAttack, ATTACKER, PEGA_BALL_PROXY} from "./PegaBall_exp.sol";

// Patch verification for the PegaBall free-ticket drain (June 2025).
//
// The fix (patch/fix.diff): the hasETHBalance modifier on buyGames / buyGamesFrom now
// requires msg.value == gamePrice * amount (reverting with the contract's own
// IncorrectPaymentAmount()) instead of checking the caller's wallet balance. The patched
// runtime in patch/runtime/<address>.hex is the patched source (patch/src/...) compiled
// with the on-chain contract's exact compiler settings, immutables carried over; it is
// built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode. The PegaBall proxy delegatecalls into that address.
//
// Run offline: _shared/run_poc.sh 2025-06-PegaBall_exp --match-path test/PegaBall_patch.sol -vv

interface IPegaBallFull {
    function vendorRegistration(address referrer, address receiverWallet) external;
    function buyGames(uint256 amount) external payable;
    function buyGamesFrom(uint256 amount) external payable;
    function gamePrice() external view returns (uint256);
    function platformPool() external view returns (uint256);
}

contract PegaBallPatchTest is Test {
    address constant IMPL = 0x29003DD6B9970AD658314fFFB61E42F352C41630; // PegaBallV1Implementation
    IPegaBallFull constant PEGA = IPegaBallFull(PEGA_BALL_PROXY);
    string constant PATCHED_RUNTIME = "patch/runtime/0x29003dd6b9970ad658314fffb61e42f352c41630.hex";
    // The fork state already has code at this test contract's first CREATE address
    // (CreateCollision, which also breaks the original testExploit), so deploy with CREATE2.
    bytes32 constant SALT = bytes32(uint256(0xbad));

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 22_626_977);
        vm.label(PEGA_BALL_PROXY, "PegaBall Proxy");
        vm.label(IMPL, "PegaBallV1Implementation");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original code the free buyGamesFrom loop drains the proxy.
    function test_vulnerable_freeBuysDrainProxy() public {
        uint256 attackerBefore = ATTACKER.balance;
        uint256 proxyBefore = PEGA_BALL_PROXY.balance;
        new PegaBallAttack{salt: SALT}(ATTACKER).execute();
        uint256 profit = ATTACKER.balance - attackerBefore;
        emit log_named_decimal_uint("vulnerable: attacker profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: proxy before", proxyBefore, 18);
        emit log_named_decimal_uint("vulnerable: proxy after", PEGA_BALL_PROXY.balance, 18);
        assertGt(profit, 0.5 ether, "vulnerable PegaBall should pay out > 0.5 ETH");
        assertLt(PEGA_BALL_PROXY.balance, proxyBefore - 0.5 ether, "proxy should lose > 0.5 ETH");
    }

    /// Patched: the same attack reverts on its first unpaid purchase; the proxy keeps its ETH.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 attackerBefore = ATTACKER.balance;
        uint256 proxyBefore = PEGA_BALL_PROXY.balance;
        uint256 poolBefore = PEGA.platformPool();

        PegaBallAttack attack = new PegaBallAttack{salt: SALT}(ATTACKER);
        vm.expectRevert(abi.encodeWithSignature("IncorrectPaymentAmount()"));
        attack.execute();

        emit log_named_decimal_uint("patched: proxy before", proxyBefore, 18);
        emit log_named_decimal_uint("patched: proxy after", PEGA_BALL_PROXY.balance, 18);
        assertEq(ATTACKER.balance, attackerBefore, "attacker must gain nothing");
        assertEq(PEGA_BALL_PROXY.balance, proxyBefore, "proxy balance must be untouched");
        assertEq(PEGA.platformPool(), poolBefore, "no unpaid tax booked");
    }

    /// The patched contract still sells tickets: a vendor that pays the exact price gets
    /// its tickets, its receiver and referrer get their 1% cuts out of that payment, and
    /// the rest stays in PegaBall. Under- and unpaid purchases revert.
    function test_patched_paidVendorPurchaseStillWorks() public {
        _applyPatch();
        address vendor = makeAddr("vendor");
        address receiver = makeAddr("receiver");
        address referrer = makeAddr("referrer");
        uint256 price = PEGA.gamePrice() * 10;
        vm.deal(vendor, 1 ether);

        vm.prank(vendor);
        PEGA.vendorRegistration(referrer, receiver);

        // A wallet balance without an attached payment no longer buys anything.
        vm.prank(vendor);
        vm.expectRevert(abi.encodeWithSignature("IncorrectPaymentAmount()"));
        PEGA.buyGamesFrom(10);
        vm.prank(vendor);
        vm.expectRevert(abi.encodeWithSignature("IncorrectPaymentAmount()"));
        PEGA.buyGamesFrom{value: price - 1}(10);

        uint256 proxyBefore = PEGA_BALL_PROXY.balance;
        uint256 poolBefore = PEGA.platformPool();
        vm.prank(vendor);
        PEGA.buyGamesFrom{value: price}(10);

        uint256 cut = price / 100; // 10% of the 10% buy tax each
        assertEq(receiver.balance, cut, "vendor receiver gets 1% of the price");
        assertEq(referrer.balance, cut, "referrer gets 1% of the price");
        assertEq(PEGA_BALL_PROXY.balance, proxyBefore + price - 2 * cut, "PegaBall keeps the rest of the payment");
        assertEq(PEGA.platformPool(), poolBefore + price / 10 - 2 * cut, "platform pool gets the remaining 8%");
        emit log_named_decimal_uint("patched: vendor paid", price, 18);
        emit log_named_decimal_uint("patched: proxy gained", PEGA_BALL_PROXY.balance - proxyBefore, 18);
    }

    /// A direct player purchase with the exact price works, as it did on-chain.
    function test_patched_playerBuyGamesStillWorks() public {
        _applyPatch();
        address player = makeAddr("player");
        uint256 price = PEGA.gamePrice() * 25;
        vm.deal(player, price);

        uint256 proxyBefore = PEGA_BALL_PROXY.balance;
        vm.prank(player);
        PEGA.buyGames{value: price}(25);
        assertEq(player.balance, 0);
        assertEq(PEGA_BALL_PROXY.balance, proxyBefore + price, "the whole payment stays in PegaBall");
    }
}
