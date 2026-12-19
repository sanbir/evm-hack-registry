// SPDX-License-Identifier: MIT
pragma solidity >=0.8.18;

import "forge-std/Test.sol";
import "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import "../src/symm/contracts/storages/MuonStorage.sol";
// Patched diamond (patch/src/test/…): LiquidationFacetImpl calls the patched LibMuon,
// whose liquidation hash is the one SYMMIO shipped in PR 34.
import "../patch/src/test/26346-h-1-liquidatepartya-requires-signature-which-doesnt-have-non.sol";

// The control (the stale signature drains partyA on the original code) is
// test/26346-h-1-liquidatepartya-requires-signature-which-doesnt-have-non_exp.sol.
//
// Run offline:
// forge test --offline -vv
contract LiquidationNoncePatchTest is Test {
    address internal constant PARTY_A = address(0xA11CE);
    address internal constant PARTY_B = address(0xB0B);
    address internal constant LIQUIDATOR = address(0xBEEF);
    uint256 internal constant QUOTE_ID = 1;
    uint256 internal constant SYMBOL_ID = 1;
    uint256 internal constant GATEWAY_KEY = 0xC0FFEE;

    function _fresh() internal returns (SymmioDiamond symm) {
        symm = new SymmioDiamond();
        symm.grantLiquidator(LIQUIDATOR);
        symm.configMuon(1, vm.addr(GATEWAY_KEY), 1e6);
        symm.setPartyABalances(PARTY_A, 109e18, 6e18, 10e18, 4e18);
        symm.setupPosition(QUOTE_ID, PARTY_A, PARTY_B, SYMBOL_ID, 100e18, 10e18, 6e18, 10e18, 4e18);
    }

    function _blank(int256 upnl) internal view returns (LiquidationSig memory s) {
        uint256[] memory ids = new uint256[](1);
        ids[0] = SYMBOL_ID;
        uint256[] memory px = new uint256[](1);
        px[0] = 9e18;
        s = LiquidationSig({
            reqId: hex"01",
            timestamp: block.timestamp,
            liquidationId: bytes("liquidation-round-1"),
            upnl: upnl,
            totalUnrealizedLoss: upnl,
            symbolIds: ids,
            prices: px,
            gatewaySignature: hex"",
            sigs: SchnorrSign({signature: 0, owner: address(0), nonce: address(0)})
        });
    }

    function _sign(bytes32 h) internal returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 sg) = vm.sign(GATEWAY_KEY, ECDSA.toEthSignedMessageHash(h));
        return abi.encodePacked(r, sg, v);
    }

    /// Hash the vulnerable schema still used by the diamond's liqSigHash helper:
    /// "verifyPrices" and no party nonce. This is the signature the exploit replays.
    function _oldSig(SymmioDiamond symm, int256 upnl) internal returns (LiquidationSig memory s) {
        s = _blank(upnl);
        s.gatewaySignature = _sign(symm.liqSigHash(s, PARTY_A));
    }

    /// Hash PR 34's schema: method "verifyLiquidationSig" and partyANonces[partyA].
    function _boundSig(SymmioDiamond symm, int256 upnl, uint256 nonce) internal returns (LiquidationSig memory s) {
        s = _blank(upnl);
        bytes32 h = keccak256(
            abi.encodePacked(
                uint256(1),
                s.reqId,
                s.liquidationId,
                address(symm),
                "verifyLiquidationSig",
                PARTY_A,
                nonce,
                s.upnl,
                s.totalUnrealizedLoss,
                s.symbolIds,
                s.prices,
                s.timestamp,
                block.chainid
            )
        );
        s.gatewaySignature = _sign(h);
    }

    /// Same attack as the PoC: a signature made while partyA was liquidatable is
    /// replayed after partyANonces advances. The patched verifier rejects it and
    /// partyA's 109e18 allocated balance stays put.
    function test_patched_exploitBlocked() public {
        SymmioDiamond symm = _fresh();
        LiquidationSig memory stale = _oldSig(symm, -100e18);
        symm.setPartyANonce(PARTY_A, 1);

        assertGt(symm.availableForLiquidation(-5e18, PARTY_A), 0, "true upnl: solvent");
        assertLt(symm.availableForLiquidation(-100e18, PARTY_A), 0, "stale upnl: looks liquidatable");
        assertEq(symm.allocatedOf(PARTY_A), 109e18);

        vm.prank(LIQUIDATOR);
        vm.expectRevert(bytes("LibMuon: Gateway is not valid"));
        symm.liquidatePartyA(PARTY_A, stale);

        assertEq(symm.allocatedOf(PARTY_A), 109e18, "solvent partyA keeps 109e18");
        assertFalse(symm.liquidationStatusOf(PARTY_A), "partyA not flagged liquidated");
        emit log_named_uint("allocated after stale replay", symm.allocatedOf(PARTY_A));

        // The Playground runs Exploit.run(), which signs the same nonce-free payload.
        Exploit exploit = new Exploit();
        vm.expectRevert(bytes("LibMuon: Gateway is not valid"));
        exploit.run();
        assertFalse(exploit.proven());
        assertEq(exploit.partyALossWei(), 0);
    }

    /// A signature over the fixed schema, taken at the current nonce, still
    /// liquidates a party who is actually insolvent. allocated 109e18 -> 0.
    function test_patched_honestLiquidationStillSeizesInsolventParty() public {
        SymmioDiamond symm = _fresh();
        LiquidationSig memory sig = _boundSig(symm, -100e18, 0);
        assertEq(symm.allocatedOf(PARTY_A), 109e18);
        assertLt(symm.availableForLiquidation(-100e18, PARTY_A), 0);

        vm.startPrank(LIQUIDATOR);
        symm.liquidatePartyA(PARTY_A, sig);
        assertTrue(symm.liquidationStatusOf(PARTY_A), "insolvent partyA enters liquidation");
        assertEq(symm.liqDetailUpnl(PARTY_A), -100e18);
        symm.setSymbolsPrice(PARTY_A, sig);
        uint256[] memory qs = new uint256[](1);
        qs[0] = QUOTE_ID;
        symm.liquidatePositionsPartyA(PARTY_A, qs);
        vm.stopPrank();

        assertEq(symm.allocatedOf(PARTY_A), 0, "insolvent partyA fully liquidated");
        emit log_named_uint("allocated after honest liquidation", symm.allocatedOf(PARTY_A));
    }

    /// The nonce is what makes the signature expire: the same bound signature
    /// that is valid at nonce 0 is rejected after the nonce advances, and a
    /// fresh signature of the true (solvent) upnl is rejected by the solvency check.
    function test_patched_nonceBumpAndSolventPartyAreRejected() public {
        SymmioDiamond symm = _fresh();
        LiquidationSig memory boundAtZero = _boundSig(symm, -100e18, 0);
        symm.setPartyANonce(PARTY_A, 1);

        vm.prank(LIQUIDATOR);
        vm.expectRevert(bytes("LibMuon: Gateway is not valid"));
        symm.liquidatePartyA(PARTY_A, boundAtZero);
        assertEq(symm.allocatedOf(PARTY_A), 109e18, "replay after nonce bump seized nothing");

        LiquidationSig memory fresh = _boundSig(symm, -5e18, 1);
        assertGt(symm.availableForLiquidation(-5e18, PARTY_A), 0);
        vm.prank(LIQUIDATOR);
        vm.expectRevert(bytes("LiquidationFacet: PartyA is solvent"));
        symm.liquidatePartyA(PARTY_A, fresh);
        assertEq(symm.allocatedOf(PARTY_A), 109e18, "solvent partyA keeps 109e18");
        assertFalse(symm.liquidationStatusOf(PARTY_A));
    }
}
