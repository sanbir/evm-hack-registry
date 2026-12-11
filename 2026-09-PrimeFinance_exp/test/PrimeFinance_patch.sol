// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.16;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
// The attack contract of the PoC, unchanged: the same flash loan, the same two captured
// DON-signed reports, the same swap / deposit / borrow.
import {PrimeFinanceExploit} from "./PrimeFinance_exp.sol";

// Patch verification for the PrimeFi DataStreamConsumer (HyperEVM, Sep 2026).
//
// The fix (patch/fix.diff): in every schema branch, verifyReport() reverts with
// StaleReport unless the verified report's observationsTimestamp is newer than the
// updatedAt already stored for that feed and its expiresAt has not passed. The patched
// runtime in patch/runtime/<address>.hex is the patched source (patch/src/...) compiled
// with the on-chain contract's exact compiler settings, immutables carried over; it is
// built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-09-PrimeFinance_exp --match-path test/PrimeFinance_patch.sol -vv

interface IConsumer {
    function verifyReport(bytes calldata payload) external;
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80);
}

interface IVerifierProxy {
    function verify(bytes calldata payload, bytes calldata parameterPayload) external payable returns (bytes memory);
}

contract PrimeFinancePatchTest is Test {
    address constant CONSUMER = 0x04EDBF3904789d80B0C991e0B66577F2208A2bE6;
    address constant VERIFIER_PROXY = 0x60fAa7faC949aF392DFc858F5d97E3EEfa07E9EB;
    address constant AWHYPE = 0xCF4642EF89683D0299B59738b1Cc3AC0177348Ba; // holds the WHYPE reserve
    IERC20 constant WHYPE = IERC20(0x5555555555555555555555555555555555555555);
    // Lending-oracle middlewares registered in the consumer (feedIdByMiddleware, read from storage).
    address constant PRFI_MIDDLEWARE = 0xe2B8DBfc83a89D649a248De57eB0f7B9269f8855;
    bytes32 constant PRFI_FEED = 0x0002dec7106df74b537116b4810113452c0e457fdac43d250482897057be233b;

    // The replayed PRFI report (REPORT_1 of the PoC): observed 2025-10-02, expired 2025-11-01.
    uint32 constant REPLAY_OBSERVED = 1759435272;
    uint32 constant REPLAY_EXPIRES = 1762027272;

    string constant PATCHED_RUNTIME = "patch/runtime/0x04edbf3904789d80b0c991e0b66577f2208a2be6.hex";

    // Same layout as DataStreamConsumer.ReportV2 (schema v2, used by the PRFI stream).
    struct ReportV2 {
        bytes32 feedId;
        uint32 validFromTimestamp;
        uint32 observationsTimestamp;
        uint192 nativeFee;
        uint192 linkFee;
        uint32 expiresAt;
        int192 benchmarkPrice;
    }

    error StaleReport(bytes32 feedId, uint32 observationsTimestamp, uint32 expiresAt);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8564", 46_060_986);
        vm.label(CONSUMER, "DataStreamConsumer");
        vm.label(AWHYPE, "aWHYPE");
    }

    function _applyPatch() internal {
        vm.etch(CONSUMER, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _prfiRoundAsMiddleware() internal returns (int256 answer, uint256 updatedAt) {
        vm.prank(PRFI_MIDDLEWARE);
        (, answer,, updatedAt,) = IConsumer(CONSUMER).latestRoundData();
    }

    /// Control: on the original consumer the replayed reports reprice PRFI and the reserve is drained.
    function test_vulnerable_reserveDrained() public {
        uint256 reserveBefore = WHYPE.balanceOf(AWHYPE);
        (int256 priceBefore,) = _prfiRoundAsMiddleware();

        PrimeFinanceExploit exploit = new PrimeFinanceExploit();
        exploit.run();

        (int256 priceAfter, uint256 updatedAfter) = _prfiRoundAsMiddleware();
        uint256 drained = reserveBefore - WHYPE.balanceOf(AWHYPE);
        emit log_named_decimal_int("vulnerable: PRFI price before", priceBefore, 18);
        emit log_named_decimal_int("vulnerable: PRFI price after", priceAfter, 18);
        emit log_named_decimal_uint("vulnerable: WHYPE drained from reserve", drained, 18);
        emit log_named_decimal_uint("vulnerable: attacker profit", WHYPE.balanceOf(address(this)), 18);

        assertEq(updatedAfter, REPLAY_OBSERVED, "stale PRFI report stored");
        assertGt(priceAfter, priceBefore * 50, "PRFI repriced ~52x");
        assertEq(drained, 425_521_620_381_705_945_356, "reserve drained");
        assertGt(WHYPE.balanceOf(address(this)), 395e18, "attacker profits");
    }

    /// Same attack against the patched consumer: the first replayed report is rejected,
    /// the whole flash-loan callback unwinds, the price and the reserve are untouched.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 reserveBefore = WHYPE.balanceOf(AWHYPE);
        (int256 priceBefore, uint256 updatedBefore) = _prfiRoundAsMiddleware();
        assertGt(updatedBefore, REPLAY_OBSERVED, "setup: a newer PRFI round is already stored");

        PrimeFinanceExploit exploit = new PrimeFinanceExploit();
        vm.expectRevert(abi.encodeWithSelector(StaleReport.selector, PRFI_FEED, REPLAY_OBSERVED, REPLAY_EXPIRES));
        exploit.run();

        (int256 priceAfter, uint256 updatedAfter) = _prfiRoundAsMiddleware();
        emit log_named_decimal_int("patched: PRFI price (unchanged)", priceAfter, 18);
        emit log_named_decimal_uint("patched: aWHYPE reserve before", reserveBefore, 18);
        emit log_named_decimal_uint("patched: aWHYPE reserve after", WHYPE.balanceOf(AWHYPE), 18);
        emit log_named_decimal_uint("patched: attacker profit", WHYPE.balanceOf(address(this)), 18);

        assertEq(priceAfter, priceBefore, "PRFI price unchanged");
        assertEq(updatedAfter, updatedBefore, "PRFI round unchanged");
        assertEq(WHYPE.balanceOf(AWHYPE), reserveBefore, "reserve intact");
        assertEq(WHYPE.balanceOf(address(this)), 0, "attacker got nothing");
        assertEq(WHYPE.balanceOf(address(exploit)), 0, "exploit contract got nothing");
    }

    // ---- functionality: keepers can still push fresh reports ----
    // A fresh DON-signed report cannot be produced in a test, so the VerifierProxy's
    // verify() is mocked to return the decoded report a valid signature would yield.
    // Everything after it (schema dispatch, the new check, the store, latestRoundData)
    // is the patched consumer's real code.

    function _pushV2(uint32 observed, uint32 expiresAt, int192 price) internal {
        _pushV2From(address(this), observed, expiresAt, price);
    }

    function _pushV2From(address caller, uint32 observed, uint32 expiresAt, int192 price) internal {
        bytes memory verified = abi.encode(
            ReportV2({
                feedId: PRFI_FEED,
                validFromTimestamp: observed,
                observationsTimestamp: observed,
                nativeFee: 0,
                linkFee: 0,
                expiresAt: expiresAt,
                benchmarkPrice: price
            })
        );
        vm.mockCall(VERIFIER_PROXY, abi.encodeWithSelector(IVerifierProxy.verify.selector), abi.encode(verified));
        // Any v2 payload: the consumer reads the schema from the first two bytes of reportData.
        vm.prank(caller);
        IConsumer(CONSUMER).verifyReport(_v2Payload());
        vm.clearMockedCalls();
    }

    function _v2Payload() internal pure returns (bytes memory) {
        bytes memory reportData = abi.encode(PRFI_FEED); // starts with 0x0002 → schema v2
        bytes32[3] memory ctx;
        return abi.encode(ctx, reportData, new bytes32[](0), new bytes32[](0), bytes32(0));
    }

    /// A fresh, unexpired report from anyone (no role added) is stored and served to the lending oracle.
    function test_patched_freshReportStillStored() public {
        _applyPatch();
        (, uint256 updatedBefore) = _prfiRoundAsMiddleware();
        uint32 observed = uint32(block.timestamp);
        assertGt(observed, updatedBefore, "setup: newer than the stored round");

        _pushV2From(makeAddr("keeper"), observed, observed + 1 days, 2_300_000_000_000_000);

        (int256 answer, uint256 updatedAt) = _prfiRoundAsMiddleware();
        assertEq(answer, 2_300_000_000_000_000, "fresh price stored");
        assertEq(updatedAt, observed, "updatedAt = report observation time");

        // A later round is accepted too.
        vm.warp(block.timestamp + 60);
        _pushV2(observed + 60, observed + 1 days, 2_310_000_000_000_000);
        (answer, updatedAt) = _prfiRoundAsMiddleware();
        assertEq(answer, 2_310_000_000_000_000, "next round stored");
        assertEq(updatedAt, observed + 60, "next round time");
    }

    /// Out-of-order, duplicate and expired reports are rejected and leave the stored round alone.
    function test_patched_staleAndExpiredReportsRejected() public {
        _applyPatch();
        uint32 observed = uint32(block.timestamp);
        _pushV2(observed, observed + 1 days, 2_300_000_000_000_000);

        // Same round again (a replay of the current report).
        vm.expectRevert(abi.encodeWithSelector(StaleReport.selector, PRFI_FEED, observed, observed + 1 days));
        this.pushV2External(observed, observed + 1 days, 99e18);

        // Older than the stored round but not yet expired.
        vm.expectRevert(abi.encodeWithSelector(StaleReport.selector, PRFI_FEED, observed - 10, observed + 1 days));
        this.pushV2External(observed - 10, observed + 1 days, 99e18);

        // Newer than the stored round but already past its own expiry.
        vm.warp(block.timestamp + 2 days);
        vm.expectRevert(abi.encodeWithSelector(StaleReport.selector, PRFI_FEED, observed + 100, observed + 1 days));
        this.pushV2External(observed + 100, observed + 1 days, 99e18);

        (int256 answer, uint256 updatedAt) = _prfiRoundAsMiddleware();
        assertEq(answer, 2_300_000_000_000_000, "stored price unchanged");
        assertEq(updatedAt, observed, "stored round unchanged");
    }

    function pushV2External(uint32 observed, uint32 expiresAt, int192 price) external {
        _pushV2(observed, expiresAt, price);
    }
}
