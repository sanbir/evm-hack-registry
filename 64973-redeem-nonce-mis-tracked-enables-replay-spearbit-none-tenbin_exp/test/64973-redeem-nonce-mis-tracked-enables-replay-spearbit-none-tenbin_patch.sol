// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Controller.redeem records
// the used nonce under order.payer, the key verifyOrder checks, instead of under the
// recovered signer. This is the fix Tenbin shipped (commit d04a30df, verified by
// Spearbit). Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the replay it runs.
import "../patch/src/test/64973-redeem-nonce-mis-tracked-enables-replay-spearbit-none-tenbin.sol";

// Patch verification for finding 64973 (redeem nonce mis-tracked enables replay).
// The control (the replay succeeds on the original code) is the PoC's own test,
// test/64973-redeem-nonce-mis-tracked-enables-replay-spearbit-none-tenbin_exp.sol.
//
// Run offline: forge test --offline -vv
contract RedeemNonceReplayPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant VICTIM = 0x000000000000000000000000000000000000b0b0;
    address internal constant DELEGATE = 0x00000000000000000000000000000000de1E6A7E;

    uint256 internal constant REPLAYS = 3;
    uint256 internal constant COLLATERAL_AMOUNT = 1000 ether;
    uint256 internal constant ASSET_AMOUNT = 500 ether;
    uint256 internal constant NONCE = 42;

    /// Same attack, patched Controller: the second redeem of the same order reverts
    /// with "nonce used", so the whole run (and every transfer and burn in it) is
    /// rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("nonce used"));
        e.run();

        // Nothing was deployed or moved: the run's state is fully rolled back.
        assertEq(e.controllerAddr(), address(0), "run rolled back");
        assertEq(e.attackerCollateral(), 0, "attacker got no collateral");
        assertEq(e.victimAssetBurned(), 0, "victim assets not burned");
    }

    /// The patched redeem itself, step by step: the delegated order is honoured exactly
    /// once and every replay is refused, so the manager and the payer lose only one
    /// order's worth.
    function test_patched_delegatedOrderRedeemsOnce() public {
        (MiniToken collateral, AssetToken assetToken, Manager mgr, Controller controller) = _deploy();

        Order memory order = _order(address(collateral), NONCE);
        Signature memory sig = Signature({signer: DELEGATE});

        controller.redeem(order, sig);
        assertEq(collateral.balanceOf(ATTACKER), COLLATERAL_AMOUNT, "first redeem paid once");
        assertEq(assetToken.balanceOf(VICTIM), (REPLAYS - 1) * ASSET_AMOUNT, "payer burned once");
        assertTrue(controller.nonces(VICTIM, NONCE), "payer nonce consumed");

        for (uint256 i = 1; i < REPLAYS; i++) {
            vm.expectRevert(bytes("nonce used"));
            controller.redeem(order, sig);
        }

        assertEq(collateral.balanceOf(ATTACKER), COLLATERAL_AMOUNT, "no replay payout");
        assertEq(collateral.balanceOf(address(mgr)), (REPLAYS - 1) * COLLATERAL_AMOUNT, "manager keeps the rest");
        assertEq(assetToken.balanceOf(VICTIM), (REPLAYS - 1) * ASSET_AMOUNT, "payer keeps the rest");
    }

    /// Honest flow: the payer can redeem again with a fresh nonce, and a direct
    /// (non-delegated) order, where signer == payer, works as before.
    function test_patched_freshNoncesStillRedeem() public {
        (MiniToken collateral, AssetToken assetToken, Manager mgr, Controller controller) = _deploy();

        // Delegated order, nonce 42.
        controller.redeem(_order(address(collateral), NONCE), Signature({signer: DELEGATE}));
        // Same payer, next nonce, still delegated.
        controller.redeem(_order(address(collateral), NONCE + 1), Signature({signer: DELEGATE}));
        // Same payer signing directly, third nonce.
        controller.redeem(_order(address(collateral), NONCE + 2), Signature({signer: VICTIM}));

        assertEq(collateral.balanceOf(ATTACKER), REPLAYS * COLLATERAL_AMOUNT, "three distinct orders paid");
        assertEq(collateral.balanceOf(address(mgr)), 0, "manager paid each order once");
        assertEq(assetToken.balanceOf(VICTIM), 0, "payer burned once per order");
        assertTrue(controller.nonces(VICTIM, NONCE), "nonce 42 consumed");
        assertTrue(controller.nonces(VICTIM, NONCE + 1), "nonce 43 consumed");
        assertTrue(controller.nonces(VICTIM, NONCE + 2), "nonce 44 consumed");
        assertFalse(controller.nonces(DELEGATE, NONCE), "signer slot no longer written");
    }

    function _deploy()
        internal
        returns (MiniToken collateral, AssetToken assetToken, Manager mgr, Controller controller)
    {
        collateral = new MiniToken("Collateral", "COLL");
        assetToken = new AssetToken("Asset", "AST");
        mgr = new Manager();
        controller = new Controller(address(mgr), address(assetToken));

        assetToken.setBurner(address(controller));
        controller.grantMinter(address(this));

        collateral.mint(address(mgr), REPLAYS * COLLATERAL_AMOUNT);
        mgr.approveCollateral(address(collateral), address(controller), type(uint256).max);
        assetToken.mint(VICTIM, REPLAYS * ASSET_AMOUNT);
    }

    function _order(address collateral, uint256 nonce) internal pure returns (Order memory) {
        return Order({
            payer: VICTIM,
            recipient: ATTACKER,
            collateral_token: collateral,
            collateral_amount: COLLATERAL_AMOUNT,
            asset_amount: ASSET_AMOUNT,
            nonce: nonce
        });
    }
}
