// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Compound cTUSD sweepToken issue (Mar 2022).
//
// The fix (patch/fix.diff): CErc20.sweepToken() starts with
//   require(msg.sender == admin, "CErc20::sweepToken: only admin can sweep tokens");
// the line Compound added in compound-protocol commit a3214f6 (PR #152).
// The patched runtime in patch/runtime/<address>.hex is the patched source compiled with
// the on-chain CErc20Delegate's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched"
// mode. It is etched over the cTUSD implementation 0xa035b9…, which the cTUSD proxy
// delegatecalls.
//
// Run offline: _shared/run_poc.sh 2022-03-CompoundTusd_exp --match-path test/CompoundTusd_patch.sol -vv

interface ICTokenSweep {
    function sweepToken(address token) external;
    function admin() external view returns (address);
    function underlying() external view returns (address);
    function getCash() external view returns (uint256);
}

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
}

/// A plain token someone sends to cTUSD by mistake (what sweepToken exists for).
contract StrayToken {
    mapping(address => uint256) public balanceOf;

    constructor(uint256 supply) {
        balanceOf[msg.sender] = supply;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract CompoundTusdPatchTest is Test {
    ICTokenSweep constant CTUSD = ICTokenSweep(0x12392F67bdf24faE0AF363c24aC620a2f67DAd86);
    address constant CTUSD_IMPL = 0xa035b9e130F2B1AedC733eEFb1C67Ba4c503491F; // CErc20Delegate
    IERC20Min constant TUSD = IERC20Min(0x0000000000085d4780B73119b644AE5ecd22b376); // underlying
    address constant TUSD_LEGACY = 0x8dd5fbCe2F6a956C3022bA3663759011Dd51e73E; // second entry point
    string constant PATCHED_RUNTIME = "patch/runtime/0xa035b9e130f2b1aedc733eefb1c67ba4c503491f.hex";

    address admin;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 14_266_479);
        admin = CTUSD.admin();
        vm.label(address(CTUSD), "cTUSD");
        vm.label(CTUSD_IMPL, "CErc20Delegate");
        vm.label(address(TUSD), "TUSD");
        vm.label(TUSD_LEGACY, "legacyTUSD");
        vm.label(admin, "cTUSD admin");
    }

    function _applyPatch() internal {
        vm.etch(CTUSD_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original code anyone empties cTUSD's TUSD into the admin address.
    function test_vulnerable_anyoneSweepsMarketTusd() public {
        uint256 marketBefore = TUSD.balanceOf(address(CTUSD));
        uint256 adminBefore = TUSD.balanceOf(admin);
        assertGt(marketBefore, 0);

        CTUSD.sweepToken(TUSD_LEGACY); // the PoC's call, from a non-admin caller

        emit log_named_decimal_uint("vulnerable: cTUSD TUSD before", marketBefore, 18);
        emit log_named_decimal_uint("vulnerable: cTUSD TUSD after", TUSD.balanceOf(address(CTUSD)), 18);
        assertEq(TUSD.balanceOf(address(CTUSD)), 0, "market emptied");
        assertEq(TUSD.balanceOf(admin), adminBefore + marketBefore, "whole balance moved to admin");
        assertEq(CTUSD.getCash(), 0, "cash (and with it the exchange rate) collapses");
    }

    /// Patched: the same call from the same caller reverts and the market keeps its TUSD.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 marketBefore = TUSD.balanceOf(address(CTUSD));
        uint256 adminBefore = TUSD.balanceOf(admin);
        uint256 cashBefore = CTUSD.getCash();

        vm.expectRevert(bytes("CErc20::sweepToken: only admin can sweep tokens"));
        CTUSD.sweepToken(TUSD_LEGACY);

        emit log_named_decimal_uint("patched: cTUSD TUSD after", TUSD.balanceOf(address(CTUSD)), 18);
        assertEq(TUSD.balanceOf(address(CTUSD)), marketBefore, "market keeps its TUSD");
        assertEq(TUSD.balanceOf(admin), adminBefore, "nothing moved to admin");
        assertEq(CTUSD.getCash(), cashBefore, "cash unchanged");
    }

    /// Patched: the admin can still rescue a token sent to cTUSD by mistake; others cannot.
    function test_patched_adminStillSweepsStrayToken() public {
        _applyPatch();
        StrayToken stray = new StrayToken(1_000e18);
        stray.transfer(address(CTUSD), 250e18);

        address someone = makeAddr("someone");
        vm.prank(someone);
        vm.expectRevert(bytes("CErc20::sweepToken: only admin can sweep tokens"));
        CTUSD.sweepToken(address(stray));
        assertEq(stray.balanceOf(address(CTUSD)), 250e18, "stray token untouched by non-admin");

        vm.prank(admin);
        CTUSD.sweepToken(address(stray));
        assertEq(stray.balanceOf(address(CTUSD)), 0, "swept out of cTUSD");
        assertEq(stray.balanceOf(admin), 250e18, "admin received the stray tokens");

        // The existing underlying guard still applies, even to the admin.
        vm.prank(admin);
        vm.expectRevert(bytes("CErc20::sweepToken: can not sweep underlying token"));
        CTUSD.sweepToken(address(TUSD));
    }
}
