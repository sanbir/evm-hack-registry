// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";

// Patch verification for Saturn Protocol sUSDat SAT-001 (withdrawal freeze via the
// strcBalance / vestingAmount desync).
//
// The fix (patch/fix.diff): burnQueuedShares() requires
// `strcAmount <= strcBalance - getUnvestedAmount()` (the guard convertFromStrc() already
// has), so a withdrawal-queue settlement can only burn vested STRC and
// strcBalance >= getUnvestedAmount() always holds. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/src/StakedUSDat.sol)
// compiled with the on-chain implementation's exact compiler settings, immutables carried
// over; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code
// the EVM Playground runs in "Patched" mode. It is etched over the StakedUSDat
// implementation behind the sUSDat proxy.
//
// The original test files in test/ no longer compile (two contract headers are missing),
// so they are skipped here; the control test below replays the PoC's attack itself.
//
// Run: _shared/run_poc.sh 2026-04-SaturnProtocol_exp --skip SaturnProtocol_exp.sol \
//        --skip 2026-04-SaturnProtocol.sol -vv

interface ISUSDatPatch {
    function burnQueuedShares(uint256 shares, uint256 strcAmount) external;
    function convertFromStrc(uint256 strcAmount, uint256 usdatAmount, uint256 strcSalePrice) external;
    function getUnvestedAmount() external view returns (uint256);
    function strcBalance() external view returns (uint256);
    function usdatBalance() external view returns (uint256);
    function vestingAmount() external view returns (uint256);
    function vestingPeriod() external view returns (uint256);
    function totalAssets() external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
}

contract SaturnProtocolPatchTest is Test {
    ISUSDatPatch constant SUSDAT = ISUSDatPatch(0xD166337499E176bbC38a1FBd113Ab144e5bd2Df7);
    address constant IMPL = 0x2005E0CA201a37694125fF267ae57872bEA0a0Ce; // StakedUSDat implementation
    address constant WQ = 0x4Bc9FEC04F0F95e9b42a3EF18F3C96fB57923D2e; // WithdrawalQueue
    address constant PROCESSOR = 0x09D6E34cE24D54890fF0BC6a090b5f880F8C729f;
    address constant CL_AGG = 0xf4d2076277fff631EFC4385Ab36b1f7734218d23; // Chainlink STRC/USD
    int256 constant STRC_PRICE_ANSWER = 9518500000; // live round at the fork block (95.185, 8dp)
    string constant PATCHED_RUNTIME = "patch/runtime/0x2005e0ca201a37694125ff267ae57872bea0a0ce.hex";

    error InsufficientBalance();

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 25322900);
        vm.label(address(SUSDAT), "sUSDat");
        vm.label(IMPL, "StakedUSDat");
        vm.label(WQ, "WithdrawalQueue");
    }

    function _applyPatch() internal {
        vm.etch(IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's settlement: burn one STRC unit past the vested balance (the live state
    /// already carries an active, partly unvested reward).
    function _burnPastVested() internal view returns (uint256) {
        return SUSDAT.strcBalance() - SUSDAT.getUnvestedAmount() + 1;
    }

    /// Control: on the original code the settlement pushes strcBalance below the unvested
    /// reward, and totalAssets() / convertFromStrc() then underflow (panic 0x11).
    function test_vulnerable_settlementFreezesTotalAssets() public {
        uint256 assetsBefore = SUSDAT.totalAssets();
        uint256 burn = _burnPastVested();
        vm.prank(WQ);
        SUSDAT.burnQueuedShares(0, burn);

        uint256 bal = SUSDAT.strcBalance();
        uint256 unvested = SUSDAT.getUnvestedAmount();
        emit log_named_uint("vulnerable: totalAssets before (USDat 6dp)", assetsBefore);
        emit log_named_uint("vulnerable: burned STRC", burn);
        emit log_named_uint("vulnerable: strcBalance after", bal);
        emit log_named_uint("vulnerable: getUnvestedAmount", unvested);
        assertLt(bal, unvested, "strcBalance fell below the unvested reward");

        vm.expectRevert(stdError.arithmeticError);
        SUSDAT.totalAssets();

        vm.prank(PROCESSOR);
        vm.expectRevert(stdError.arithmeticError);
        SUSDAT.convertFromStrc(1, 1, uint256(STRC_PRICE_ANSWER));
    }

    /// The patched contract: the same settlement reverts with InsufficientBalance() and the
    /// vault's accounting and valuation are untouched.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 balBefore = SUSDAT.strcBalance();
        uint256 assetsBefore = SUSDAT.totalAssets();
        uint256 burn = _burnPastVested();

        vm.prank(WQ);
        vm.expectRevert(InsufficientBalance.selector);
        SUSDAT.burnQueuedShares(0, burn);

        uint256 unvested = SUSDAT.getUnvestedAmount();
        emit log_named_uint("patched: burn attempted", burn);
        emit log_named_uint("patched: strcBalance after", SUSDAT.strcBalance());
        emit log_named_uint("patched: getUnvestedAmount", unvested);
        emit log_named_uint("patched: totalAssets after (USDat 6dp)", SUSDAT.totalAssets());
        assertEq(SUSDAT.strcBalance(), balBefore, "strcBalance unchanged");
        assertGe(SUSDAT.strcBalance(), unvested, "invariant strcBalance >= unvested holds");
        assertEq(SUSDAT.totalAssets(), assetsBefore, "totalAssets still works and is unchanged");
    }

    /// The patch keeps settlement working: the queue can burn shares against any amount
    /// up to the full vested balance, totalAssets() keeps working, and once the reward has
    /// vested the rest of the balance can be settled too.
    function test_patched_settlementOfVestedStrcStillWorks() public {
        _applyPatch();
        uint256 shares = 1_000e18;
        deal(address(SUSDAT), WQ, SUSDAT.balanceOf(WQ) + 2 * shares, true);
        uint256 supplyBefore = SUSDAT.totalSupply();
        uint256 wqBefore = SUSDAT.balanceOf(WQ);
        uint256 balBefore = SUSDAT.strcBalance();

        // An ordinary batch.
        vm.prank(WQ);
        SUSDAT.burnQueuedShares(shares, 1_000e6);
        assertEq(SUSDAT.strcBalance(), balBefore - 1_000e6, "STRC booked out");
        assertEq(SUSDAT.balanceOf(WQ), wqBefore - shares, "queue shares burned");
        assertEq(SUSDAT.totalSupply(), supplyBefore - shares, "supply reduced");

        // The largest batch the vested balance allows: exactly up to the unvested reward.
        uint256 unvested = SUSDAT.getUnvestedAmount();
        uint256 vested = SUSDAT.strcBalance() - unvested;
        vm.prank(WQ);
        SUSDAT.burnQueuedShares(shares, vested);
        assertEq(SUSDAT.strcBalance(), unvested, "only the unvested reward is left");
        assertEq(SUSDAT.totalAssets(), SUSDAT.usdatBalance(), "totalAssets works: no vested STRC left");
        emit log_named_uint("patched: settled vested STRC", vested);
        emit log_named_uint("patched: strcBalance left (= unvested)", SUSDAT.strcBalance());

        // After the vesting period the reward is vested and can be settled as well.
        vm.warp(block.timestamp + SUSDAT.vestingPeriod() + 1);
        vm.mockCall(
            CL_AGG,
            abi.encodeWithSignature("latestRoundData()"),
            abi.encode(uint80(1168), STRC_PRICE_ANSWER, block.timestamp, block.timestamp, uint80(1168))
        );
        assertEq(SUSDAT.getUnvestedAmount(), 0, "reward fully vested");
        uint256 rest = SUSDAT.strcBalance();
        vm.prank(WQ);
        SUSDAT.burnQueuedShares(0, rest);
        assertEq(SUSDAT.strcBalance(), 0, "whole balance settled");
        assertEq(SUSDAT.totalAssets(), SUSDAT.usdatBalance(), "totalAssets still works");
    }
}
