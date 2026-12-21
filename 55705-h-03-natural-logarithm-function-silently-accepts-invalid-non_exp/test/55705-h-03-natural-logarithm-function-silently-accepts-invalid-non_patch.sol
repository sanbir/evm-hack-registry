// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {packedFloat} from "../src/Types.sol";
import {Float128} from "../src/Float128.sol";
// Patched Ln: Forte PR #37 / commit 6aaaca7 rejects input <= 0 with
// "float128: ln undefined". The original src/Ln.sol is left unchanged so the
// PoC control tests still etch the vulnerable runtime.
import {Ln as LnPatched} from "../patch/src/src/Ln.sol";
import {MiniERC20} from "../src/consumer/MiniERC20.sol";
import {SpreadOptionVault} from "../src/consumer/SpreadOptionVault.sol";

// Patch verification for finding 55705 (Ln.ln silently accepts non-positive
// inputs). The control (an OTM holder is paid ln(2)*1000 on the original
// library) is the PoC's own tests in
// test/55705-h-03-natural-logarithm-function-silently-accepts-invalid-non_exp.sol.
//
// Run offline: forge test --offline -vv
contract PoC_55705_PatchTest is Test {
    using Float128 for packedFloat;

    // Same pinned library address as foundry.toml / the Playground injection.
    address internal constant LN_LIB = 0x0000000000000000000000000000000000006C6E;

    MiniERC20 internal asset;
    SpreadOptionVault internal vault;

    address internal writer = address(0xBEEF);
    address internal attacker = address(0xA11CE5);

    function setUp() public {
        // Etch the patched Ln runtime at the address SpreadOptionVault is linked to.
        // foundry.toml sets bytecode_hash = none and cbor_metadata = false, so these
        // are the same bytes written to patch/codeoverride for the Playground.
        vm.etch(LN_LIB, type(LnPatched).runtimeCode);

        asset = new MiniERC20("USD Stable", "USD", 18);
        vault = new SpreadOptionVault(asset);

        asset.mint(writer, 10_000e18);
        vm.startPrank(writer);
        asset.approve(address(vault), type(uint256).max);
        vault.fund(10_000e18);
        vm.stopPrank();
    }

    /// Same OTM settlement as the Playground Exploit: strike 100, expiry 98.
    /// Patched ln(-2) reverts, so the worthless option pays nothing.
    function test_patched_exploitBlocked() public {
        packedFloat notional = Float128.toPackedFloat(1000, 0);
        packedFloat strike = Float128.toPackedFloat(100, 0);

        uint256 attackerBefore = asset.balanceOf(attacker);
        uint256 collateralBefore = vault.collateral();

        uint256 idOtm = vault.open(attacker, notional, strike);

        vm.expectRevert(bytes("float128: ln undefined"));
        vault.settle(idOtm, Float128.toPackedFloat(98, 0));

        assertEq(asset.balanceOf(attacker), attackerBefore, "attacker received nothing");
        assertEq(vault.collateral(), collateralBefore, "writer collateral intact");
        assertEq(vault.collateral(), 10_000e18, "vault still holds the 10,000 written");
        (,,, bool settled) = vault.positions(idOtm);
        assertFalse(settled, "reverted settle rolls back the settled flag");
    }

    /// Honest in-the-money settlement still pays notional * ln(2).
    function test_patched_itmSettleStillPays() public {
        packedFloat notional = Float128.toPackedFloat(1000, 0);
        packedFloat strike = Float128.toPackedFloat(100, 0);

        uint256 idItm = vault.open(writer, notional, strike);
        uint256 payItm = vault.settle(idItm, Float128.toPackedFloat(102, 0)); // delta = +2

        assertEq(payItm, 693147180559945309417, "ITM payout is still ln(2)*1000");
        assertEq(asset.balanceOf(writer), payItm, "writer received the ITM payout");
        assertEq(vault.collateral(), 10_000e18 - payItm, "collateral reduced by the honest payout");

        (int256 m, int256 e) = Float128.decode(LnPatched.ln(Float128.toPackedFloat(2, 0)));
        assertEq(m, 69314718055994530941723212145817656807, "ln(2) mantissa unchanged");
        assertEq(e, -38, "ln(2) exponent unchanged");
    }

    /// Domain checks: zero and negative inputs revert; a positive input still logs.
    function test_patched_nonPositiveLnReverts() public {
        packedFloat zero = Float128.toPackedFloat(0, 0);
        packedFloat neg = Float128.toPackedFloat(98, 0).sub(Float128.toPackedFloat(100, 0));
        (int256 mNeg,) = Float128.decode(neg);
        assertLt(mNeg, 0, "delta -2 is negative");

        vm.expectRevert(bytes("float128: ln undefined"));
        LnPatched.ln(zero);

        vm.expectRevert(bytes("float128: ln undefined"));
        LnPatched.ln(neg);

        (int256 m,) = Float128.decode(LnPatched.ln(Float128.toPackedFloat(2, 0)));
        assertEq(m, 69314718055994530941723212145817656807, "ln(2) still returns");
    }
}
