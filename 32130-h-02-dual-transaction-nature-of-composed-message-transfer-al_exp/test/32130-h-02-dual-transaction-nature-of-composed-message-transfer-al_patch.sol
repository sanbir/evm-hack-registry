// SPDX-License-Identifier: MIT
pragma solidity ^0.8.22;

import "forge-std/Test.sol";
// The PATCHED synthetic file: same Exploit, same doubles, but its ASDRouterView now
// inherits the patched ASDRouter (patch/src/src/canto/contracts/asd/asdRouter.sol),
// which only accepts lzCompose from the LayerZero endpoint.
import "../patch/src/test/32130-h-02-dual-transaction-nature-of-composed-message-transfer-al.sol";

/// The control (the attack succeeding on the original router) is the PoC's own tests:
/// test/32130-h-02-dual-transaction-nature-of-composed-message-transfer-al_exp.sol and the
/// Playground's Exploit in test/32130-h-02-dual-transaction-nature-of-composed-message-transfer-al.sol.
contract PoC_32130_Patch is Test {
    uint32 internal constant CANTO_EID = 1;
    uint256 internal constant AMOUNT = 100e18;
    address internal constant VICTIM = address(0xBEEF);
    address internal attackerEOA = address(0xA11CE);

    Exploit internal ex;

    function setUp() public {
        // Same deployment as the Playground run: the exploit contract builds the
        // protocol and LayerZero has already delivered the victim's 100 USDC OFT
        // to the router (transaction 1 of the composed transfer).
        ex = new Exploit();
    }

    function _message(address receiver) internal view returns (bytes memory) {
        bytes memory composeMsg = abi.encode(
            uint32(CANTO_EID), // _dstLzEid -> local transfer branch
            receiver, // _dstReceiver
            address(ex.asd()), // _dstAsdAddress
            address(ex.asd()), // _cantoAsdAddress
            uint256(0), // _minAmountASD
            VICTIM, // _cantoRefundAddress
            uint256(0) // _feeForSend
        );
        return abi.encodePacked(uint64(1), uint32(999), AMOUNT, bytes32(uint256(uint160(VICTIM))), composeMsg);
    }

    /// Same attack, same Exploit.run(): the front-run lzCompose now reverts and the
    /// victim's delivered OFT stays in the router for the real compose.
    function test_patched_exploitBlocked() public {
        assertEq(ex.usdcOFT().balanceOf(address(ex.router())), AMOUNT, "precondition: OFT delivered to router");

        vm.expectRevert(bytes("ASDROUTER: only lz endpoint"));
        ex.run();

        assertEq(ex.asd().balanceOf(address(ex)), 0, "attacker got no asD");
        assertEq(ex.asd().totalSupply(), 0, "no asD minted");
        assertEq(ex.usdcOFT().balanceOf(address(ex.router())), AMOUNT, "victim's OFT still in the router");
    }

    /// An EOA calling the router directly (the PoC_32130 variant) is blocked the same way.
    function test_patched_directCallFromAnyoneReverts() public {
        ASDRouterView router = ex.router();
        address oft = address(ex.usdcOFT());
        bytes memory message = _message(attackerEOA);
        vm.prank(attackerEOA);
        vm.expectRevert(bytes("ASDROUTER: only lz endpoint"));
        router.lzCompose(oft, bytes32(uint256(1)), message, attackerEOA, "");
        assertEq(ex.asd().balanceOf(attackerEOA), 0, "attacker got no asD");
        assertEq(ex.usdcOFT().balanceOf(address(router)), AMOUNT, "victim's OFT still in the router");
    }

    /// Honest flow: the LayerZero endpoint delivers the composed message; the full
    /// deposit -> swap -> mint -> send pipeline runs and the victim gets 100 asD.
    function test_patched_endpointComposeDeliversToReceiver() public {
        ASDRouterView router = ex.router();
        assertEq(router.cantoLzEndpoint(), address(ex.lz()), "router trusts the endpoint");

        address oft = address(ex.usdcOFT());
        address endpoint = address(ex.lz());
        bytes memory forged = _message(attackerEOA);
        bytes memory message = _message(VICTIM);

        // A front-run attempt reverts and leaves the funds in place...
        vm.prank(attackerEOA);
        vm.expectRevert(bytes("ASDROUTER: only lz endpoint"));
        router.lzCompose(oft, bytes32(uint256(1)), forged, attackerEOA, "");

        // ...and the endpoint's compose (transaction 2) pays the real receiver.
        vm.prank(endpoint);
        router.lzCompose(oft, bytes32(uint256(1)), message, address(0xE0), "");

        assertEq(ex.asd().balanceOf(VICTIM), AMOUNT, "victim receives 100 asD");
        assertEq(ex.asd().balanceOf(attackerEOA), 0, "attacker got nothing");
        assertEq(ex.usdcOFT().balanceOf(address(router)), 0, "router's delivered OFT consumed");
        assertEq(ex.asd().balanceOf(address(router)), 0, "router keeps no asD");
    }
}
