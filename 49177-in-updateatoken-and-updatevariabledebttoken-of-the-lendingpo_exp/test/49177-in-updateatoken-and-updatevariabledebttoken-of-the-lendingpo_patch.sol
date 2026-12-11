// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LendingPoolConfigurator.updateAToken
// builds the initialize payload with abi.encodeCall and passes input.reserveType after decimals,
// the fix Cod3x shipped in commit 8bc4648c. UpdateATokenInput gains the reserveType field the
// real struct carries, and the Exploit's input sets it to 1 (the reserve the deposit is on).
// Everything else is byte-for-byte the vulnerable file.
import "../patch/src/test/49177-in-updateatoken-and-updatevariabledebttoken-of-the-lendingpo.sol";

// Patch verification for finding 49177 (updateAToken omits reserveType from the encoded call).
// The control (the aToken stores index 224 on the original code) is the PoC's own test,
// test/49177-in-updateatoken-and-updatevariabledebttoken-of-the-lendingpo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49177PatchTest is Test {
    address internal constant USER = 0x3333333333333333333333333333333333333333;

    function _input(uint256 reserveType) internal pure returns (LendingPoolConfigurator.UpdateATokenInput memory) {
        return LendingPoolConfigurator.UpdateATokenInput({
            asset: address(0xA11CE),
            reserveType: reserveType,
            incentivesController: address(0xB0B),
            decimals: 18,
            name: "aWETH",
            symbol: "aWETH",
            params: ""
        });
    }

    /// Same run, patched configurator: word 4 of the payload is reserveType 1, not the
    /// name offset 224, so the run's check that the index was shifted fails. Replaying the
    /// same update afterwards leaves the depositor's 1000e18 visible.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AToken broken = e.broken();
        LendingPoolConfigurator cfg = e.cfg();

        vm.expectRevert(bytes("shifted index"));
        e.run();

        // Rolled back: no shifted index was recorded, nothing reported as 0.
        assertEq(e.storedIndex(), 0, "no shifted index recorded");
        assertEq(e.offBy(), 0, "no shortfall recorded");
        assertEq(broken.balances(1, USER), 1000 ether, "deposit still on reserve 1");

        // The same update through the patched updateAToken stores the right reserve.
        uint256 stored = cfg.updateAToken(_input(1));
        assertEq(stored, 1, "word 4 is reserveType 1");
        assertEq(broken.reserveType(), 1, "aToken points at reserve 1");
        assertEq(broken.balanceOf(USER), 1000 ether, "balanceOf reads the 1000e18 deposit");
        emit log_named_uint("patched stored index", stored);
        emit log_named_uint("patched balanceOf", broken.balanceOf(USER));
    }

    /// The patched updateAToken points the aToken at whichever reserve the input names,
    /// and its payload agrees word-for-word on the reserve index with the PoC's
    /// reference encoder (updateATokenFixed).
    function test_patched_updateATokenTracksTheNamedReserve() public {
        AToken token = new AToken();
        AToken ref = new AToken();
        LendingPoolConfigurator cfg = new LendingPoolConfigurator(address(this), token);
        LendingPoolConfigurator cfgRef = new LendingPoolConfigurator(address(this), ref);
        token.deposit(1, USER, 1000 ether);
        token.deposit(2, USER, 250 ether);

        assertEq(cfg.updateAToken(_input(2)), 2, "reserve 2 stored");
        assertEq(token.balanceOf(USER), 250 ether, "reads reserve 2");

        assertEq(cfg.updateAToken(_input(1)), 1, "reserve 1 stored");
        assertEq(token.balanceOf(USER), 1000 ether, "reads reserve 1");

        assertEq(cfg.updateAToken(_input(0)), 0, "reserve 0 stored");
        assertEq(token.balanceOf(USER), 0, "reserve 0 is empty");

        for (uint256 rt = 0; rt < 3; rt++) {
            assertEq(cfg.updateAToken(_input(rt)), cfgRef.updateATokenFixed(_input(rt), rt), "same index as reference");
        }
    }
}
