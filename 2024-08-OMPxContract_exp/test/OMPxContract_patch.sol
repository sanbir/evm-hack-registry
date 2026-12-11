// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";
import {AttackerC, IOMPxContract} from "./OMPxContract_exp.sol";

// Patch verification for the OMPxContract purchase/buyBack round-trip drain (Aug 2024).
//
// The fix (patch/fix.diff): getBuyBackPrice() divides the ETH reserve by the CIRCULATING
// OMPX supply (totalSupply - the contract's own unsold inventory) instead of the total
// supply. The patched runtime in patch/runtime/<address>.hex is the patched source compiled
// with the on-chain contract's exact settings (solc 0.4.21, optimizer 200); it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2024-08-OMPxContract_exp --match-path test/OMPxContract_patch.sol -vv

interface IOMPxQuotes {
    function purchase(uint256 tokensToPurchase, uint256 maxPrice) external payable returns (uint256);
    function buyBack(uint256 tokensToBuyBack, uint256 minPrice) external;
    function getBuyBackPrice(uint256 buyBackValue) external view returns (uint256);
}

interface IOMPxToken {
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
}

/// The PoC's round trip (buy the whole OMPX inventory, sell it straight back), but with a
/// price limit the attacker can choose freely and its own ETH instead of a flash loan. Used to
/// show the patched quotes make purchase -> buyBack a loss even when the attacker accepts the
/// new, higher purchase price.
contract RoundTripper {
    IOMPxQuotes constant OMPX_EX = IOMPxQuotes(0x09A80172ED7335660327cD664876b5df6FE06108);
    IOMPxToken constant OMPX_TOKEN = IOMPxToken(0x633B041C41f61D04089880D7B5C7ED0F10fF6f85);

    function run(uint256 maxPrice) external {
        OMPX_EX.purchase{value: address(this).balance}(OMPX_TOKEN.balanceOf(address(OMPX_EX)), maxPrice);
        OMPX_EX.buyBack(OMPX_TOKEN.balanceOf(address(this)), 1);
    }

    receive() external payable {}
}

contract OMPxContractPatchTest is Test {
    address constant EXCHANGE = 0x09A80172ED7335660327cD664876b5df6FE06108; // OMPxContract
    IOMPxQuotes constant EX = IOMPxQuotes(EXCHANGE);
    IOMPxToken constant TOKEN = IOMPxToken(0x633B041C41f61D04089880D7B5C7ED0F10fF6f85);
    string constant PATCHED_RUNTIME = "patch/runtime/0x09a80172ed7335660327cd664876b5df6fe06108.hex";

    bytes32 constant SALT = keccak256("OMPxContract_patch");

    address attacker = makeAddr("attacker");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 20_468_780 - 1);
        vm.label(EXCHANGE, "OMPxContract");
        vm.label(address(TOKEN), "OMPxToken");
    }

    function _applyPatch() internal {
        vm.etch(EXCHANGE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _circulating() internal view returns (uint256) {
        return TOKEN.totalSupply() - TOKEN.balanceOf(EXCHANGE);
    }

    /// Control: on the original code the PoC's attack (7 purchase -> buyBack round trips on a
    /// 100 WETH Balancer flash loan) drains ~4.37 ETH from OMPxContract.
    function test_vulnerable_roundTripDrainsReserve() public {
        uint256 exBefore = EXCHANGE.balance;
        vm.startPrank(attacker);
        AttackerC attackerC = new AttackerC{salt: SALT}(); // CREATE2: the fork state already has code at the CREATE address
        attackerC.attack();
        vm.stopPrank();
        emit log_named_decimal_uint("vulnerable: attacker profit (ETH)", attacker.balance, 18);
        emit log_named_decimal_uint("vulnerable: OMPxContract lost (ETH)", exBefore - EXCHANGE.balance, 18);
        assertGt(attacker.balance, 4.3 ether, "vulnerable OMPxContract should be drained");
        assertEq(exBefore - EXCHANGE.balance, attacker.balance, "the profit is the exchange's ETH");
    }

    /// Patched: the same attack contract, same calls, same fork block. The first purchase()
    /// is quoted against the circulating supply, ~4.8x above the attacker's 1e13 limit, so it
    /// reverts and the flash loan unwinds; the exchange keeps every wei.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 exBefore = EXCHANGE.balance;
        uint256 quote = EX.getBuyBackPrice(0) * 150 / 100; // the purchase quote for the whole inventory
        emit log_named_uint("patched: purchase quote (wei/OMPX)", quote);
        emit log_named_uint("attacker's maxPrice   (wei/OMPX)", 10_000_000_000_000);
        assertGt(quote, 10_000_000_000_000, "honest quote exceeds the attacker's price limit");

        vm.startPrank(attacker);
        AttackerC attackerC = new AttackerC{salt: SALT}(); // CREATE2: the fork state already has code at the CREATE address
        vm.expectRevert(bytes(""));
        attackerC.attack();
        vm.stopPrank();

        emit log_named_decimal_uint("patched: attacker balance (ETH)", attacker.balance, 18);
        emit log_named_decimal_uint("patched: OMPxContract balance (ETH)", EXCHANGE.balance, 18);
        assertEq(attacker.balance, 0, "attacker gains nothing");
        assertEq(EXCHANGE.balance, exBefore, "OMPxContract keeps its reserve");
    }

    /// Patched, stronger attacker: accept the new purchase quote (1.5x coefficient, priced on the
    /// pre-deposit reserve exactly as purchase() does) and repeat the whole-inventory round trip
    /// with 100 ETH for as many of the PoC's 7 rounds as it can still afford. Every round loses
    /// ETH; the exchange's reserve only grows.
    function test_patched_roundTripLosesAtAnyAcceptedPrice() public {
        _applyPatch();
        uint256 exBefore = EXCHANGE.balance;
        RoundTripper rt = new RoundTripper();
        vm.deal(address(rt), 100 ether);
        uint256 rounds;
        for (uint256 i = 0; i < 7; i++) {
            uint256 quote = EX.getBuyBackPrice(0) * 150 / 100;
            uint256 before = address(rt).balance;
            if (TOKEN.balanceOf(EXCHANGE) * quote / 1e18 > before) break; // can no longer buy the whole inventory
            uint256 exRound = EXCHANGE.balance;
            rt.run(quote);
            rounds++;
            assertLt(address(rt).balance, before, "each round trip loses ETH");
            assertGt(EXCHANGE.balance, exRound, "each round trip adds to the reserve");
            if (i == 0) emit log_named_decimal_uint("patched: round 1 loss (ETH)", before - address(rt).balance, 18);
        }
        assertGt(rounds, 0);
        emit log_named_uint("patched: round trips completed", rounds);
        emit log_named_decimal_uint("patched: ETH left of 100", address(rt).balance, 18);
        emit log_named_decimal_uint("patched: OMPxContract gained (ETH)", EXCHANGE.balance - exBefore, 18);
        assertEq(EXCHANGE.balance - exBefore, 100 ether - address(rt).balance, "the loss stays in the exchange");
    }

    /// Patched: an honest user buys 100,000 OMPX and sells them back. Both legs work, the buyer
    /// pays exactly the quote, and the buyback pays less than the purchase (the spread stays with
    /// the reserve). Every circulating token can still be redeemed from the reserve.
    /// (100,000 OMPX uses the 150 discount tier, the tier the PoC's fork state records.)
    function test_patched_purchaseAndBuyBackStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        vm.deal(alice, 10 ether);
        uint256 amount = 100_000e18;
        uint256 quote = EX.getBuyBackPrice(0) * 150 / 100;
        uint256 cost = quote * amount / 1e18;

        vm.prank(alice);
        uint256 got = EX.purchase{value: 5 ether}(amount, quote);
        assertEq(got, amount, "alice receives the 100,000 OMPX she asked for");
        assertEq(TOKEN.balanceOf(alice), amount);
        assertEq(alice.balance, 10 ether - cost, "only the quoted cost is kept, the rest refunded");

        uint256 sellPrice = EX.getBuyBackPrice(0);
        assertLt(sellPrice, quote, "the buyback quote is below the purchase quote");
        vm.prank(alice); // OMPxContract owns OMPxToken, so buyBack needs no approval
        EX.buyBack(amount, sellPrice);
        assertEq(TOKEN.balanceOf(alice), 0);
        assertEq(alice.balance, 10 ether - cost + amount * sellPrice / 1e18, "paid out at the buyback quote");
        assertLt(alice.balance, 10 ether, "a round trip costs the spread");
        emit log_named_decimal_uint("patched: alice paid (ETH)", cost, 18);
        emit log_named_decimal_uint("patched: alice got back (ETH)", amount * sellPrice / 1e18, 18);

        // Solvency: redeeming every circulating token at the quote never needs more ETH than held.
        assertLe(_circulating() * EX.getBuyBackPrice(0) / 1e18, EXCHANGE.balance, "reserve covers all holders");
    }
}
