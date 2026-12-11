// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): after a partial fill,
// CLOB._matchIncomingOrder removes a maker order whose remainder fell below
// minLimitOrderAmountInBase (refunding the remainder to the maker), the audit's
// recommended mitigation. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/64870-h-02-dust-orders-can-block-order-posting-code4rena-gte-gte-g.sol";

// Patch verification for finding 64870 (GTE CLOB H-02, dust orders block order posting).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/64870-h-02-dust-orders-can-block-order-posting-code4rena-gte-gte-g_exp.sol.
//
// Run offline: forge test --offline -vv
contract DustOrderPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant MAKER_A = 0x000000000000000000000000000000000000aaaa;
    address internal constant MAKER_B = 0x000000000000000000000000000000000000BbBB;

    uint256 internal constant BASE_SIZE = 1e18;
    uint256 internal constant LOT_SIZE = 1e6;
    uint256 internal constant MIN_LIMIT = 1e9;
    uint256 internal constant PRICE = 1e11;
    uint256 internal constant HEALTHY = 1e9;

    bytes32 internal constant METADATA_POSITION =
        keccak256(abi.encode(uint256(keccak256("MarketMetadataStorage")) - 1)) & ~bytes32(uint256(0xff));

    function _newClob() internal returns (CLOB clob) {
        clob = new CLOB();
        clob.initMarket(
            MarketConfig({quoteToken: address(0), baseToken: address(0), quoteSize: BASE_SIZE, baseSize: BASE_SIZE}),
            MarketSettings({
                status: true,
                maxLimitsPerTx: 255,
                minLimitOrderAmountInBase: MIN_LIMIT,
                tickSize: 1,
                lotSizeInBase: LOT_SIZE
            })
        );
    }

    // MarketMetadata: slot+0 orderIdCounter, +1 numBids, +2 numAsks, +3 baseTokenOpenInterest
    function _numAsks(CLOB clob) internal view returns (uint256) {
        return uint256(vm.load(address(clob), bytes32(uint256(METADATA_POSITION) + 2)));
    }

    function _baseOpenInterest(CLOB clob) internal view returns (uint256) {
        return uint256(vm.load(address(clob), bytes32(uint256(METADATA_POSITION) + 3)));
    }

    /// Same attack, patched CLOB: the grinding fill no longer leaves dust, so the healthy
    /// 10-lot fill executes and the exploit's own `require(blocked)` reverts the run.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("PoC failed: dust did not block the incoming fill"));
        e.run();

        // No fill was blocked and no harm was recorded.
        assertFalse(e.blockedByZeroCostTrade(), "no fill blocked by ZeroCostTrade");
        assertEq(e.sinkBlockedOrders(), 0, "no blocked order recorded");
        assertEq(e.markerAddr(), address(0), "run rolled back");
    }

    /// The attack's steps against the patched CLOB: maker A's one-lot remainder is removed
    /// (not left resting), and the same 10-lot fill reaches maker B and executes.
    function test_patched_dustRemovedAndFillExecutes() public {
        CLOB clob = _newClob();
        clob.placeAsk(MAKER_A, PRICE, HEALTHY);
        clob.placeAsk(MAKER_B, PRICE, HEALTHY);

        (uint256 q1, uint256 b1) = clob.fillBuy(HEALTHY - LOT_SIZE, PRICE);
        assertEq(b1, HEALTHY - LOT_SIZE, "grinding fill took 999 lots");
        assertEq(q1, 99, "grinding fill paid 99 quote units");

        // No dust at the head: maker A's 1-lot remainder was removed, B is next.
        assertEq(clob.askOrderAmount(PRICE), HEALTHY, "head is maker B, no dust");
        assertEq(_numAsks(clob), 1, "only maker B rests");
        assertEq(_baseOpenInterest(clob), HEALTHY, "open interest = maker B only");

        // The healthy 10-lot fill that reverted on the original code now executes.
        (uint256 q2, uint256 b2) = clob.fillBuy(10 * LOT_SIZE, PRICE);
        assertEq(b2, 10 * LOT_SIZE, "taker received 10 lots");
        assertEq(q2, 1, "taker paid 1 quote unit");
        // Maker B (posted at exactly the minimum) is now below it too, so it is removed and
        // refunded rather than left as the next dust order.
        assertEq(_numAsks(clob), 0, "maker B's sub-minimum remainder removed");
        assertEq(_baseOpenInterest(clob), 0, "open interest fully released");
    }

    /// Honest partial fills still work: a remainder at or above the minimum keeps resting,
    /// and full fills across several makers are unchanged.
    function test_patched_partialAndFullFillsStillWork() public {
        CLOB clob = _newClob();
        clob.placeAsk(MAKER_A, PRICE, 5 * HEALTHY);

        (, uint256 b1) = clob.fillBuy(2 * HEALTHY, PRICE);
        assertEq(b1, 2 * HEALTHY, "partial fill");
        assertEq(clob.askOrderAmount(PRICE), 3 * HEALTHY, "remainder >= minimum keeps resting");
        assertEq(_numAsks(clob), 1, "order still on book");
        assertEq(_baseOpenInterest(clob), 3 * HEALTHY, "open interest tracks remainder");

        // Remainder exactly at the minimum is not dust.
        clob.fillBuy(2 * HEALTHY, PRICE);
        assertEq(clob.askOrderAmount(PRICE), HEALTHY, "remainder == minimum keeps resting");

        clob.placeAsk(MAKER_B, PRICE, HEALTHY);
        (uint256 q3, uint256 b3) = clob.fillBuy(2 * HEALTHY, PRICE);
        assertEq(b3, 2 * HEALTHY, "full fill across both makers");
        assertEq(q3, 200, "quote for 2e9 base at price 1e11");
        assertEq(_numAsks(clob), 0, "book empty");
        assertEq(_baseOpenInterest(clob), 0, "no open interest left");
    }
}
