// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): L1BTCRedeemerWormhole now
// approves the TBTCVault and calls `tbtcVault.unmint(amount)` before it grants the Bridge
// a Bank allowance, so its satoshi balance in the Bank is credited before the Bridge pulls
// it. This is threshold-network/tbtc-v2 commit 57a61c36. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import {
    Exploit,
    L1BTCRedeemerWormhole,
    MiniToken,
    Bank,
    Bridge,
    TBTCVault,
    WormholeTokenBridge,
    BitcoinTx,
    IBridgeTypes
} from "../patch/src/test/63508-requestredemption-reverts-because-l1btcredeemerwormholes-ban.sol";

// Patch verification for finding 63508 (Wormhole redemptions revert because the
// redeemer's Bank balance is never credited). The control (every redemption reverts on
// the original code) is the PoC's own test,
// test/63508-requestredemption-reverts-because-l1btcredeemerwormholes-ban_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63508PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant SATOSHI_MULTIPLIER = 10**10;
    uint256 internal constant REDEEM_TBTC = 10 ether;

    bytes20 internal constant WALLET_PUBKEY_HASH =
        bytes20(0x1234567890AbcdEF1234567890aBcdef12345678);
    bytes internal constant SCRIPT = hex"76a9141234567890abcdef1234567890abcdef1234567888ac";

    struct Env {
        MiniToken tbtc;
        Bank bank;
        Bridge bridge;
        TBTCVault vault;
        WormholeTokenBridge wh;
        L1BTCRedeemerWormhole redeemer;
    }

    function _deploy(uint256 bridgedAmount, bytes memory script) internal returns (Env memory env) {
        env.tbtc = new MiniToken("tBTC", "tBTC");
        env.bank = new Bank();
        env.bridge = new Bridge(env.bank);
        env.vault = new TBTCVault(env.tbtc, env.bank);
        env.wh = new WormholeTokenBridge(env.tbtc, bridgedAmount, script, bytes32(uint256(uint160(0xB0B))));
        env.redeemer = new L1BTCRedeemerWormhole(
            address(env.bridge),
            address(env.tbtc),
            address(env.bank),
            address(env.vault),
            address(env.wh)
        );
    }

    function _utxo() internal pure returns (BitcoinTx.UTXO memory) {
        return BitcoinTx.UTXO({
            txHash: bytes32(uint256(0xDEAD)),
            txOutputIndex: 0,
            txOutputValue: uint64(REDEEM_TBTC / SATOSHI_MULTIPLIER)
        });
    }

    function _redemptionKey(bytes20 walletPubKeyHash, bytes memory script) internal pure returns (uint256 key) {
        bytes32 scriptHash = keccak256(script);
        /* solhint-disable-next-line no-inline-assembly */
        assembly {
            mstore(0, scriptHash)
            mstore(32, walletPubKeyHash)
            key := keccak256(0, 52)
        }
    }

    /// Same run, patched redeemer: the Wormhole redemption no longer reverts, so the
    /// exploit's check that it did (`require(redemptionReverted, ...)`) fails and no tBTC
    /// is recorded as stranded. The identical redemption, replayed directly against the
    /// patched redeemer, completes and the Bridge holds the 10 tBTC worth of satoshis.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("expected Wormhole redemption to revert (DoS)"));
        e.run();

        // The run was rolled back: nothing marked as stranded.
        assertFalse(e.redemptionReverted(), "no revert recorded");
        assertEq(e.lockedTbtc(), 0, "no stranded tBTC recorded");
        assertEq(e.markerAddr(), address(0), "marker never kept");

        // The same redemption (same amount, wallet, UTXO, payload) on the patched code.
        Env memory env = _deploy(REDEEM_TBTC, SCRIPT);
        env.redeemer.requestRedemption(WALLET_PUBKEY_HASH, _utxo(), hex"00");

        uint64 sats = uint64(REDEEM_TBTC / SATOSHI_MULTIPLIER);
        assertEq(env.bank.balanceOf(address(env.bridge)), sats, "Bridge pulled 1e9 sat");
        assertEq(env.bank.balanceOf(address(env.redeemer)), 0, "redeemer's credit fully used");
        assertEq(env.tbtc.balanceOf(address(env.redeemer)), 0, "bridged tBTC unminted, none stranded");
        assertEq(env.tbtc.totalSupply(), 0, "10 tBTC burned by the vault");

        IBridgeTypes.RedemptionRequest memory req =
            env.bridge.pendingRedemptions(_redemptionKey(WALLET_PUBKEY_HASH, SCRIPT));
        assertEq(req.redeemer, address(env.redeemer), "pending redemption recorded");
        assertEq(req.requestedAmount, sats, "requested 1e9 sat");

        console2.log("Bridge Bank balance (sat)", env.bank.balanceOf(address(env.bridge)));
    }

    /// The patched redeemer still converts precisely: the Bridge is asked for the satoshi
    /// value of what arrived (sub-satoshi dust is dropped by the 1e18 -> 1e8 conversion),
    /// the vault allowance is fully spent, and a second redemption to another wallet works.
    function test_patched_redemptionCreditsAndRequestsSatoshis() public {
        uint256 bridged = 1.23456789012 ether; // 123456789 sat + 0.00000000012 tBTC dust
        Env memory env = _deploy(bridged, SCRIPT);

        env.redeemer.requestRedemption(WALLET_PUBKEY_HASH, _utxo(), hex"00");

        uint64 sats = uint64(bridged / SATOSHI_MULTIPLIER);
        assertEq(sats, 123456789, "satoshi value");
        assertEq(env.bank.balanceOf(address(env.bridge)), sats, "Bridge pulled the satoshi value");
        assertEq(env.bank.balanceOf(address(env.redeemer)), 0, "no Bank balance left behind");
        assertEq(env.bank.allowance(address(env.redeemer), address(env.bridge)), 0, "Bank allowance spent");
        assertEq(env.tbtc.allowance(address(env.redeemer), address(env.vault)), 0, "vault allowance spent");
        assertEq(env.tbtc.balanceOf(address(env.redeemer)), 0, "all bridged tBTC unminted");

        IBridgeTypes.RedemptionRequest memory req =
            env.bridge.pendingRedemptions(_redemptionKey(WALLET_PUBKEY_HASH, SCRIPT));
        assertEq(req.redeemer, address(env.redeemer), "redeemer recorded");
        assertEq(req.requestedAmount, sats, "requested amount in sat");

        // A second Wormhole redemption through the same redeemer, to another wallet.
        bytes20 wallet2 = bytes20(uint160(0xBEEF));
        env.redeemer.requestRedemption(wallet2, _utxo(), hex"00");
        assertEq(env.bank.balanceOf(address(env.bridge)), 2 * uint256(sats), "second redemption pulled too");
        IBridgeTypes.RedemptionRequest memory req2 =
            env.bridge.pendingRedemptions(_redemptionKey(wallet2, SCRIPT));
        assertEq(req2.requestedAmount, sats, "second request recorded");
    }
}
