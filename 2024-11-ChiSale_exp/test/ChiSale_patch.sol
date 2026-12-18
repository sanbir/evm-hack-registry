// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {AttackerC} from "./ChiSale_exp.sol";

// Patch verification for the ChiSale (Nov 2024) revenue-share drain.
//
// The fix (patch/fix.diff): buy() pays the referrer 22% of `tokensToBuy * TOKEN_PRICE`
// (the price of the tokens actually bought) instead of 22% of the gross `msg.value`.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/ChiSale.sol) compiled with the on-chain contract's exact compiler settings
// (v0.4.21, optimizer off); it is built by crypto-training's scripts/build-poc-patch.mjs
// and is the same code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2024-11-ChiSale_exp --match-path test/ChiSale_patch.sol -vv

interface IChiSale {
    function buy(address referralAddress) external payable;
    function getSoldTokens() external view returns (uint256);
}

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
}

contract ChiSalePatchTest is Test {
    IChiSale constant SALE = IChiSale(0x050163597D9905bA66400f7B3CA8f2ef23DF702D);
    IERC20Min constant CHI = IERC20Min(0x71E1f8E809Dc8911FCAC95043bC94929a36505A5);
    address constant ATTACKER = 0xEE4073183E07Aa0FC1B96D6308793840f02B6e88;
    string constant PATCHED_RUNTIME = "patch/runtime/0x050163597d9905ba66400f7b3ca8f2ef23df702d.hex";
    // The fork state already holds code at this test contract's first CREATE address (the
    // original PoC's AttackerC, which is why test/ChiSale_exp.sol hits CreateCollision
    // offline), so AttackerC is deployed with CREATE2 instead.
    bytes32 constant SALT = keccak256("ChiSale_patch");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 21132838 - 1);
        vm.label(address(SALE), "ChiSale");
        vm.label(address(CHI), "CHI");
    }

    function _applyPatch() internal {
        vm.etch(address(SALE), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's attack: AttackerC (test/ChiSale_exp.sol, unchanged) called by the attacker EOA
    /// (msg.sender and tx.origin); the flash-loan callback runs the original on-chain attacker
    /// contract 0x931b...80eA.
    function _attack() internal {
        AttackerC attC = new AttackerC{salt: SALT}();
        vm.prank(ATTACKER, ATTACKER);
        attC.flashLoan();
    }

    /// Control: the unpatched ChiSale is drained (same attack, same fork block).
    function test_vulnerable_selfReferralDrainsChiSale() public {
        uint256 saleBefore = address(SALE).balance;
        uint256 attackerBefore = ATTACKER.balance;
        _attack();
        emit log_named_decimal_uint("vulnerable: ChiSale ETH before", saleBefore, 18);
        emit log_named_decimal_uint("vulnerable: ChiSale ETH after", address(SALE).balance, 18);
        emit log_named_decimal_uint("vulnerable: attacker EOA profit", ATTACKER.balance - attackerBefore, 18);
        assertGt(ATTACKER.balance, attackerBefore + 5.7 ether, "attacker should profit ~5.78 ETH");
        assertLt(address(SALE).balance, saleBefore, "ChiSale should lose ETH");
    }

    /// The patched contract: the same attack reverts (the attacker cannot repay its flash
    /// loan) and ChiSale keeps every wei of its ETH and CHI.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 saleBefore = address(SALE).balance;
        uint256 chiBefore = CHI.balanceOf(address(SALE));
        uint256 soldBefore = SALE.getSoldTokens();
        uint256 attackerBefore = ATTACKER.balance;

        AttackerC attC = new AttackerC{salt: SALT}();
        vm.prank(ATTACKER, ATTACKER);
        vm.expectRevert(bytes("flashLoan failed"));
        attC.flashLoan();

        emit log_named_decimal_uint("patched: ChiSale ETH before", saleBefore, 18);
        emit log_named_decimal_uint("patched: ChiSale ETH after", address(SALE).balance, 18);
        emit log_named_decimal_uint("patched: attacker EOA balance change", ATTACKER.balance - attackerBefore, 18);
        assertEq(address(SALE).balance, saleBefore, "ChiSale ETH must be untouched");
        assertEq(CHI.balanceOf(address(SALE)), chiBefore, "ChiSale CHI must be untouched");
        assertEq(SALE.getSoldTokens(), soldBefore, "no sale recorded");
        assertEq(ATTACKER.balance, attackerBefore, "attacker must not profit");
    }

    /// The attack's two buys, done directly by a funded EOA with self-referral on the patched
    /// contract: they cost the buyer money and grow ChiSale's reserve instead of draining it.
    /// (The first buy brings tokensSold to exactly 2,000,000 as in the attack; a single buy that
    /// crosses the last bonus tier hits an out-of-bounds `bonusTiers[bonusIndex]` read in the
    /// original calculateBonusTokens() and reverts, on both versions.)
    function test_patched_selfReferralBuysAreUnprofitable() public {
        _applyPatch();
        address buyer = makeAddr("buyer");
        uint256 setupValue = 1_993.493 ether; // the attack's first buy: tokensSold 6,507 -> 2,000,000
        uint256 value = 18_457.751 ether; // the exploit buy's msg.value
        vm.deal(buyer, setupValue + value);
        uint256 saleBefore = address(SALE).balance;

        vm.prank(buyer);
        SALE.buy{value: setupValue}(buyer); // not capped: referral share 22% of 1,993.493 = 438.56846 ETH
        assertEq(SALE.getSoldTokens(), 2_000_000);

        uint256 beforeCapped = buyer.balance;
        vm.prank(buyer);
        SALE.buy{value: value}(buyer); // capped at 2,500,000 CHI = 2,500 ETH of tokens

        // refund 15,957.751 ETH + referral 22% of 2,500 = 550 ETH (was 22% of 18,457.751 = 4,060.70522 ETH)
        uint256 cappedSpent = beforeCapped - buyer.balance;
        emit log_named_decimal_uint("patched: capped buy, buyer net ETH spent", cappedSpent, 18);
        emit log_named_decimal_uint("patched: ChiSale ETH gained over both buys", address(SALE).balance - saleBefore, 18);
        assertEq(cappedSpent, 2_500 ether - 550 ether, "capped buy: buyer pays the price minus a 22% share of it");
        assertEq(address(SALE).balance, saleBefore + 1_554.92454 ether + 1_950 ether, "ChiSale keeps 78% of each price");
    }

    /// The patch keeps the referral program working: a normal buy pays the referrer exactly
    /// 22% of the price of the tokens bought; the odd-wei change is refunded without a share.
    function test_patched_referralShareOnPricePaid() public {
        _applyPatch();
        address buyer = makeAddr("buyer");
        address referrer = makeAddr("referrer");
        uint256 value = 1 ether + 0.0005 ether; // 1,000 CHI + 0.0005 ETH change
        vm.deal(buyer, value);
        uint256 saleBefore = address(SALE).balance;
        uint256 soldBefore = SALE.getSoldTokens();

        vm.prank(buyer);
        SALE.buy{value: value}(referrer);

        assertEq(referrer.balance, 0.22 ether, "referrer gets 22% of the 1 ETH price");
        assertEq(buyer.balance, 0.0005 ether, "change refunded");
        assertGe(CHI.balanceOf(buyer), 1_000, "buyer receives at least the 1,000 CHI bought (plus bonus)");
        assertEq(SALE.getSoldTokens(), soldBefore + 1_000, "tokensSold grows by the tokens bought");
        assertEq(address(SALE).balance, saleBefore + 0.78 ether, "ChiSale keeps 78% of the price");
        emit log_named_uint("patched: CHI received (incl. bonus)", CHI.balanceOf(buyer));
    }
}
