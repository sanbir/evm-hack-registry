// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import "forge-std/Test.sol";
// Patched Playground contracts: Exploit still runs the same two-leg attack, but
// it deploys the patched Oracle (per-block Pyth cache from nlx-synthetics a2f22a0).
import "../patch/src/test/50882-multiple-price-fetches-leading-to-arbitrage-in-oracle-implem.sol";
import "../src/nlx/contracts/oracle/OracleUtils.sol";

// Patch verification for finding 50882 (multiple in-block Pyth fetches).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/50882-multiple-price-fetches-leading-to-arbitrage-in-oracle-implem_exp.sol.
//
// Run offline: forge test --offline -vv
contract PoC_50882_PatchTest is Test {
    bytes32 constant FEED_ID = bytes32(uint256(1));
    int64 constant PRICE_A = 226646416525;
    int64 constant PRICE_B = 226649088828;
    uint256 constant SIZE = 1_000_000;
    uint256 constant LP_RESERVE = 1e24;

    function _params(Exploit exploit, int64 p) internal view returns (OracleUtils.SetPricesParams memory) {
        address[] memory t = new address[](1);
        t[0] = exploit.token();
        bytes[] memory d = new bytes[](1);
        d[0] = abi.encode(FEED_ID, p, uint64(1), int32(0), uint64(block.timestamp));
        return OracleUtils.SetPricesParams({tokens: t, pythUpdateData: d});
    }

    /// Same attack, patched Oracle: the second setPrices reuses the cached first
    /// price, so run() reverts on the PoC's "leg2 price" check and the LP is intact.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MiniERC20 usd = exploit.usd();
        CashSettledLong venue = exploit.venue();

        vm.expectRevert(bytes("leg2 price"));
        exploit.run{value: 2}();

        assertEq(usd.balanceOf(address(venue)), LP_RESERVE, "LP reserve intact");
        assertEq(usd.balanceOf(address(exploit)), 0, "attacker got nothing");
        assertEq(exploit.profit(), 0, "no profit booked");
    }

    /// Honest keeper flow: one price per block, a later block can take a new print,
    /// and opening then closing at the cached price pays 0.
    function test_patched_sameBlockCacheAndLaterBlockStillWork() public {
        Exploit exploit = new Exploit();
        Oracle oracle = exploit.oracle();
        MiniERC20 usd = exploit.usd();
        CashSettledLong venue = exploit.venue();
        address token = exploit.token();
        vm.deal(address(exploit), 1 ether);

        vm.startPrank(address(exploit));
        oracle.setPrices{value: 1}(exploit.dataStore(), exploit.eventEmitter(), _params(exploit, PRICE_A));
        assertEq(oracle.getPrimaryPrice(token).min, uint256(uint64(PRICE_A)), "first fetch records A");
        assertEq(oracle.lastPriceUpdateBlock(token), block.number + 1, "cache stamped this block");

        venue.openLong(SIZE);
        oracle.clearAllPrices();

        // Same block, second blob: cache returns A, not B.
        oracle.setPrices{value: 1}(exploit.dataStore(), exploit.eventEmitter(), _params(exploit, PRICE_B));
        assertEq(oracle.getPrimaryPrice(token).min, uint256(uint64(PRICE_A)), "same-block refetch keeps A");
        venue.closeLong();
        assertEq(usd.balanceOf(address(exploit)), 0, "flat round-trip pays 0");
        assertEq(usd.balanceOf(address(venue)), LP_RESERVE, "LP unchanged after flat close");

        oracle.clearAllPrices();
        vm.roll(block.number + 1);
        oracle.setPrices{value: 1}(exploit.dataStore(), exploit.eventEmitter(), _params(exploit, PRICE_B));
        assertEq(oracle.getPrimaryPrice(token).min, uint256(uint64(PRICE_B)), "next block records B");
        vm.stopPrank();
    }

    /// Block 0 is a real edge: an unset cache stamp is 0, so the first fetch must
    /// still read Pyth rather than the empty cache.
    function test_patched_firstFetchWorksAtBlockZero() public {
        Exploit exploit = new Exploit();
        vm.deal(address(exploit), 1 ether);
        vm.roll(0);
        vm.startPrank(address(exploit));
        exploit.oracle().setPrices{value: 1}(
            exploit.dataStore(),
            exploit.eventEmitter(),
            _params(exploit, PRICE_A)
        );
        assertEq(
            exploit.oracle().getPrimaryPrice(exploit.token()).min,
            uint256(uint64(PRICE_A)),
            "block 0 first fetch records A"
        );
        vm.stopPrank();
    }
}
