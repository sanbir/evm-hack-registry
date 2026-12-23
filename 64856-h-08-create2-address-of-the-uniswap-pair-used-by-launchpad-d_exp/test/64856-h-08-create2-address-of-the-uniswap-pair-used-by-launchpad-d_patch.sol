// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): when createPair reverts with
// PAIR_EXISTS, Launchpad.graduate takes the pair from uniV2Factory.getPair, whoever created
// it and whatever salt the factory used; and pairFor hashes (token0, token1, launchpadLp,
// feeDistributor), the salt the factory uses for pairs the launchpad creates. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/64856-h-08-create2-address-of-the-uniswap-pair-used-by-launchpad-d.sol";

// Patch verification for finding 64856 (GTE H-08, Launchpad.pairFor salt mismatch).
// The control (graduation is stuck on the original code) is the PoC's own test,
// test/64856-h-08-create2-address-of-the-uniswap-pair-used-by-launchpad-d_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding64856PatchTest is Test {
    address internal constant TOKEN = address(0x1001);
    address internal constant QUOTE = address(0x1002);
    address internal constant LP = address(uint160(0xB10B));
    address internal constant DIST = address(uint160(0xD15D));

    /// Same run, patched Launchpad: pairFor predicts the pair the factory really deployed,
    /// so the exploit's precondition (prediction != real pair) fails and graduation of the
    /// token with a pre-existing pair goes through.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Launchpad lp = e.launchpad();
        GTELaunchpadV2PairFactory factory = e.factory();
        address realPair = e.realPair();

        // The real pair exists before graduation (created in the Exploit's constructor).
        assertGt(realPair.code.length, 0, "pair pre-exists");
        assertEq(factory.getPair(TOKEN, QUOTE), realPair, "factory registered it");

        vm.expectRevert(bytes("addresses unexpectedly match"));
        e.run();

        // The prediction is the deployed pair, not an empty address.
        address predicted = lp.predictedPair(TOKEN, QUOTE);
        assertEq(predicted, realPair, "pairFor == factory pair");
        assertFalse(e.stuck(), "no stuck graduation recorded");

        // The harm does not happen: graduate's createPair still reverts with PAIR_EXISTS,
        // the catch takes the registered pair from the factory, and graduation completes.
        lp.graduate(TOKEN);
        assertTrue(lp.graduated(TOKEN), "token graduated despite the pre-existing pair");
        assertFalse(lp.graduationReverted(), "no graduation revert");
        console2.log("predicted pair", predicted);
        console2.log("factory pair  ", realPair);
    }

    /// Honest flow: the factory knows the real Launchpad, no pair exists yet. The patched
    /// pairFor predicts the address before the pair exists, graduate creates the pair
    /// (salted with launchpadLp + feeDistributor) at exactly that address and mints to it.
    function test_patched_predictionMatchesPairCreatedByLaunchpad() public {
        // Launchpad is deployed right after the factory; compute its address up front.
        address launchpadAddr = vm.computeCreateAddress(address(this), vm.getNonce(address(this)) + 1);
        GTELaunchpadV2PairFactory factory = new GTELaunchpadV2PairFactory(launchpadAddr, LP, DIST);
        Launchpad lp = new Launchpad(address(factory), LP, DIST, factory.INIT_CODE_HASH());
        assertEq(address(lp), launchpadAddr, "launchpad address");

        lp.registerBonding(TOKEN, QUOTE);
        address predicted = lp.predictedPair(TOKEN, QUOTE);
        assertEq(predicted.code.length, 0, "no pair yet");

        lp.graduate(TOKEN);

        address created = factory.getPair(TOKEN, QUOTE);
        assertEq(created, predicted, "pair deployed where pairFor said");
        assertEq(MockPair(created).launchpadLp(), LP, "launchpad pair carries lp");
        assertEq(MockPair(created).launchpadFeeDistributor(), DIST, "and distributor");
        assertTrue(lp.graduated(TOKEN), "graduated");

        // Token order does not matter for the prediction.
        assertEq(lp.predictedPair(QUOTE, TOKEN), created, "sorted tokens");
    }

    /// The finding's precondition: a user (not the launchpad) creates the pair through the
    /// factory before graduation. The factory salts that pair with zero addresses, so no
    /// pairFor prediction points at it; the patched graduate takes it from getPair instead.
    function test_patched_graduatesWhenOutsiderPrecreatedPair() public {
        address launchpadAddr = vm.computeCreateAddress(address(this), vm.getNonce(address(this)) + 1);
        GTELaunchpadV2PairFactory factory = new GTELaunchpadV2PairFactory(launchpadAddr, LP, DIST);
        Launchpad lp = new Launchpad(address(factory), LP, DIST, factory.INIT_CODE_HASH());
        assertEq(address(lp), launchpadAddr, "launchpad address");
        lp.registerBonding(TOKEN, QUOTE);

        address user = makeAddr("user");
        vm.prank(user);
        address userPair = factory.createPair(TOKEN, QUOTE);
        assertEq(MockPair(userPair).launchpadLp(), address(0), "outsider pair is zero-salted");
        assertTrue(lp.predictedPair(TOKEN, QUOTE) != userPair, "prediction is another address");
        assertEq(lp.predictedPair(TOKEN, QUOTE).code.length, 0, "prediction is empty");

        lp.graduate(TOKEN);
        assertTrue(lp.graduated(TOKEN), "graduated through the user-created pair");
        assertFalse(lp.graduationReverted(), "no graduation revert");
        assertEq(factory.getPair(TOKEN, QUOTE), userPair, "no second pair");
        console2.log("user-created pair", userPair);
    }
}
