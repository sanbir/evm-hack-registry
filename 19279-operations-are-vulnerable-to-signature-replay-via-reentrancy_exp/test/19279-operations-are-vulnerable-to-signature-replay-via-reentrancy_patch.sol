// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Gateway.process calls
// commitNonce() before the value transfer, the reorder BLS Wallet shipped in
// commit e2ee0178. Everything else is the vulnerable file, including Exploit,
// Sink, and GatewayFixed.
import "../patch/src/test/19279-operations-are-vulnerable-to-signature-replay-via-reentrancy.sol";

// Patch verification for finding 19279 (signature replay via a late nonce).
// The control (one signature pays 2 ether on the original code) is the PoC's own
// test, test/19279-operations-are-vulnerable-to-signature-replay-via-reentrancy_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding19279PatchTest is Test {
    uint256 internal constant PK = 0x80f5ed7770667c80ced25a2b7fcee9b6e716efead38963f25436920160a83505;

    function _sign(uint256 nonce_, uint256 value) internal pure returns (uint8 v, bytes32 r, bytes32 s) {
        bytes32 inner = keccak256(abi.encode(nonce_, value));
        bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", inner));
        return vm.sign(PK, digest);
    }

    /// Same run, patched gateway: the nonce moves before the call, the nested
    /// process fails the signature check, and run() reverts on its own check
    /// that the nonce moved twice. Repeating the calls outside that check pays
    /// the sink once.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(this), 2 ether);

        vm.expectRevert(bytes("nonce did not move twice"));
        e.run{value: 2 ether}();

        assertEq(address(e.sink()).balance, 0, "rolled back: sink empty");
        assertEq(address(e.gateway()).balance, 0, "rolled back: gateway empty");
        assertEq(e.gateway().nonce(), 0, "rolled back: nonce");
        assertEq(e.received(), 0, "rolled back: received");

        // The same calls, without the exploit's assertions that demand a double pay.
        e.gateway().fund{value: 2 ether}();
        e.sink().arm(e.gateway(), address(e.sink()), 1 ether, e.V(), e.R(), e.S());
        e.gateway().process(address(e.sink()), 1 ether, e.V(), e.R(), e.S());

        assertTrue(e.sink().replayed(), "reentry was attempted");
        assertEq(address(e.sink()).balance, 1 ether, "second payment did not land");
        assertEq(e.gateway().nonce(), 1, "nonce consumed once");
        assertEq(address(e.gateway()).balance, 1 ether, "the other ether stayed in the wallet");
        console2.log("patched sink balance");
        console2.log(address(e.sink()).balance);
        console2.log("patched gateway balance");
        console2.log(address(e.gateway()).balance);
        console2.log("patched nonce");
        console2.log(e.gateway().nonce());
    }

    /// An honest payment still works: the signed 1 ether is sent, the nonce
    /// advances, the same signature cannot pay again, and a signature for the
    /// next nonce can.
    function test_patched_honestPaymentConsumesNonce() public {
        Gateway gateway = new Gateway();
        (uint8 v, bytes32 r, bytes32 s) = _sign(0, 1 ether);
        assertEq(v, 27, "same v as the exploit");
        assertEq(r, bytes32(uint256(0xcff25114537b6bb7bad341ccc9461c587c07f1590e8e97f5dcc611ae3d075af2)), "same r");
        assertEq(s, bytes32(uint256(0x68d29dafddb8e4248a24c2313cb615ccbb9ab50ae2160d7900b1f19790feda6c)), "same s");
        assertEq(gateway.recover(1 ether, 0, v, r, s), gateway.OWNER(), "owner");

        vm.deal(address(this), 2 ether);
        gateway.fund{value: 2 ether}();
        address payee = address(0xBEEF);
        gateway.process(payee, 1 ether, v, r, s);

        assertEq(payee.balance, 1 ether, "one authorized payment");
        assertEq(gateway.nonce(), 1, "nonce consumed");
        assertEq(address(gateway).balance, 1 ether, "remainder stays");

        vm.expectRevert(bytes("sig"));
        gateway.process(payee, 1 ether, v, r, s);
        assertEq(payee.balance, 1 ether, "replay paid nothing");
        assertEq(gateway.nonce(), 1, "failed check did not bump the nonce");

        (uint8 v2, bytes32 r2, bytes32 s2) = _sign(1, 1 ether);
        gateway.process(payee, 1 ether, v2, r2, s2);
        assertEq(payee.balance, 2 ether, "second authorized payment");
        assertEq(gateway.nonce(), 2, "second nonce consumed");
        assertEq(address(gateway).balance, 0, "two honest payments empty the wallet");
        console2.log("honest payee balance");
        console2.log(payee.balance);
        console2.log("honest nonce");
        console2.log(gateway.nonce());
    }
}
