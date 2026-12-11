// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
// The PATCHED copy of the Playground's synthetic file (patch/fix.diff):
// VulnerableSupraVerifier.requireHashVerified_V2 now rejects a committee id with no
// registered (all-zero) public key and the identity (0,0) signature before it calls
// the BN254 pairing precompile, the checks Supra added to its verifier after the
// incident. Everything else is byte-for-byte the original file, including
// BonzoLendExploit and the attack it runs.
import "../patch/src/test/2026-07-BonzoLend.sol";

// Patch verification for the Bonzo Lend / Supra BLS zero-signature exploit (Jul 2026).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/BonzoLend_exp.sol (testExploit).
//
// Run offline: _shared/run_poc.sh 2026-07-BonzoLend_exp -vv
contract BonzoLendPatchTest is Test {
    address constant ATTACKER = 0x9A4966152F6e10b33Cb7a37975e8619816d6a494;
    bytes32 constant FORGED_ROOT = 0xd4e6b48aef731cc8cd74b25fbaec267ff8a6269aea1f4be4ee19dda5ecbf3f7f;
    uint256 constant COMMITTEE_ID = 2;
    uint256 constant PAIR_SAUCE_WHBAR = 425;
    uint256 constant FORGED_PRICE = 1e30;
    uint256 constant COLLATERAL_SAUCE = 250e18;
    uint256 constant USDC_BORROWED = 6_634_528_202_695;
    uint256 constant POOL_USDC_LIQUIDITY = 10_000_000e6;

    // BN254 field modulus and generators (EIP-196 / EIP-197).
    uint256 constant P = 0x30644e72e131a029b85045b68181585d97816a916871ca8d3c208c16d87cfd47;
    // G2 generator, stored as the verifier reads it: [x0, x1, y0, y1] (real, imaginary).
    uint256 constant G2_X0 = 0x1800deef121f1e76426a00665e5c4479674322d4f75edadd46debd5cd992f6ed;
    uint256 constant G2_X1 = 0x198e9393920d483a7260bfb731fb5d25f1aa493335a9e71297e485b7aef312c2;
    uint256 constant G2_Y0 = 0x12c85ea5db8c6deb4aab71808dcb408fe3d1e7690c43d37b4ce6cc0166fa7daa;
    uint256 constant G2_Y1 = 0x090689d0585ff075ec9e99ad690c3395bc4b313370b38ef355acdadcd122975b;

    MockERC20 internal usdc;
    MockERC20 internal sauce;

    function setUp() public {
        // Same helper order as the Playground: USDC, then SAUCE.
        usdc = new MockERC20("USD Coin", "USDC", 6);
        sauce = new MockERC20("SAUCE", "SAUCE", 18);
    }

    /// Register a committee public key (the verifier model has no setter; Supra's
    /// verifier is configured by its owner). Slot layout: committeePublicKey is the
    /// first state variable (slot 0); a uint256[4] value occupies 4 consecutive slots.
    function _registerKey(VulnerableSupraVerifier verifier, uint256 id, uint256[4] memory pk) internal {
        bytes32 base = keccak256(abi.encode(id, uint256(0)));
        for (uint256 i; i < 4; ++i) {
            vm.store(address(verifier), bytes32(uint256(base) + i), bytes32(pk[i]));
        }
        assertEq(verifier.committeePublicKey(id, 3), pk[3], "setup: key stored");
    }

    /// Committee key = G2 generator (secret key 1). In this model's pairing layout
    /// (e(sig, G2) * e(H(m), pk) == 1, with H(m) = G1 generator (1, 2)), the matching
    /// signature is -G1 = (1, P - 2).
    function _honestKey() internal pure returns (uint256[4] memory pk) {
        pk = [G2_X0, G2_X1, G2_Y0, G2_Y1];
    }

    function _honestSig() internal pure returns (uint256[2] memory sig) {
        sig = [uint256(1), P - 2];
    }

    /// The same attack the Playground runs (BonzoLendExploit.attack()), against the patched
    /// verifier: the forged oracle update reverts, so the whole attack is rolled back.
    function test_patched_exploitBlocked() public {
        BonzoLendExploit exploit = new BonzoLendExploit(ATTACKER, usdc, sauce);

        vm.prank(ATTACKER, ATTACKER);
        vm.expectRevert(VulnerableSupraVerifier.BLSCommitteeKeyNotRegistered.selector);
        exploit.attack();

        // Nothing was borrowed or paid out.
        assertEq(usdc.balanceOf(ATTACKER), 0, "attacker got no USDC");
        assertEq(usdc.balanceOf(address(exploit)), 0, "exploit holds no USDC");
        assertEq(usdc.totalSupply(), 0, "attack rolled back (no pool seeded, no borrow)");
    }

    /// The test/BonzoLend_exp.sol flow step by step on the patched stack: the pool keeps
    /// its 10M USDC, the zero-signature update is rejected, the feed stays empty and the
    /// historical borrow is refused.
    function test_patched_forgedUpdateRejectedPoolIntact() public {
        VulnerableSupraVerifier verifier = new VulnerableSupraVerifier();
        VulnerablePullOracle oracle = new VulnerablePullOracle(verifier);
        MiniBonzoLend lend = new MiniBonzoLend(sauce, usdc, oracle);
        usdc.mint(address(lend), POOL_USDC_LIQUIDITY);
        sauce.mint(ATTACKER, COLLATERAL_SAUCE);

        uint256[2] memory zeroSig;
        // Unregistered committee (key = identity): rejected before pairing.
        vm.expectRevert(VulnerableSupraVerifier.BLSCommitteeKeyNotRegistered.selector);
        verifier.requireHashVerified_V2(FORGED_ROOT, zeroSig, COMMITTEE_ID);

        vm.startPrank(ATTACKER, ATTACKER);
        sauce.approve(address(lend), COLLATERAL_SAUCE);
        lend.depositSauce(COLLATERAL_SAUCE);

        vm.expectRevert(VulnerableSupraVerifier.BLSCommitteeKeyNotRegistered.selector);
        oracle.verifyOracleProofV2(
            FORGED_ROOT, zeroSig, COMMITTEE_ID, PAIR_SAUCE_WHBAR, FORGED_PRICE, block.timestamp
        );
        assertEq(oracle.priceOf(PAIR_SAUCE_WHBAR), 0, "feed not written");
        assertFalse(oracle.merkleSet(FORGED_ROOT), "root not consumed");

        vm.expectRevert(bytes("undercollateralized"));
        lend.borrowUSDC(USDC_BORROWED);
        vm.stopPrank();

        assertEq(usdc.balanceOf(address(lend)), POOL_USDC_LIQUIDITY, "pool keeps 10M USDC");
        assertEq(usdc.balanceOf(ATTACKER), 0, "attacker got nothing");
        assertEq(lend.usdcDebt(ATTACKER), 0, "no debt booked");

        // Even with committee 2's key registered, the identity signature is refused.
        _registerKey(verifier, COMMITTEE_ID, _honestKey());
        vm.expectRevert(VulnerableSupraVerifier.BLSIdentitySignature.selector);
        verifier.requireHashVerified_V2(FORGED_ROOT, zeroSig, COMMITTEE_ID);
    }

    /// Honest flow: a registered committee's valid signature still verifies, the oracle
    /// stores the price, and the lending market prices collateral from it. A wrong
    /// signature is still rejected by the pairing check.
    function test_patched_validCommitteeSignatureStillAccepted() public {
        VulnerableSupraVerifier verifier = new VulnerableSupraVerifier();
        VulnerablePullOracle oracle = new VulnerablePullOracle(verifier);
        MiniBonzoLend lend = new MiniBonzoLend(sauce, usdc, oracle);
        usdc.mint(address(lend), POOL_USDC_LIQUIDITY);
        _registerKey(verifier, COMMITTEE_ID, _honestKey());

        // Valid signature: accepted.
        verifier.requireHashVerified_V2(FORGED_ROOT, _honestSig(), COMMITTEE_ID);

        // Wrong (non-identity) signature: rejected by the pairing check as before.
        vm.expectRevert(VulnerableSupraVerifier.BLSIncorrectInputMessaage.selector);
        verifier.requireHashVerified_V2(FORGED_ROOT, [uint256(1), uint256(2)], COMMITTEE_ID);

        // Honest price update: 1 SAUCE = 0.05 USDC (6 dp) -> price 5e4.
        uint256 price = 5e4;
        oracle.verifyOracleProofV2(
            keccak256("honest-root"), _honestSig(), COMMITTEE_ID, PAIR_SAUCE_WHBAR, price, block.timestamp
        );
        assertEq(oracle.priceOf(PAIR_SAUCE_WHBAR), price, "honest price stored");

        // A user borrows against 250 SAUCE at the honest price: 250 * 0.05 * 80% = 10 USDC.
        address user = address(0xBEEF);
        sauce.mint(user, COLLATERAL_SAUCE);
        vm.startPrank(user);
        sauce.approve(address(lend), COLLATERAL_SAUCE);
        lend.depositSauce(COLLATERAL_SAUCE);
        assertEq(lend.maxBorrowUSDC(user), 10e6, "max borrow at honest price");
        lend.borrowUSDC(10e6);
        vm.expectRevert(bytes("undercollateralized"));
        lend.borrowUSDC(1);
        vm.stopPrank();
        assertEq(usdc.balanceOf(user), 10e6, "user borrowed 10 USDC");
    }
}
