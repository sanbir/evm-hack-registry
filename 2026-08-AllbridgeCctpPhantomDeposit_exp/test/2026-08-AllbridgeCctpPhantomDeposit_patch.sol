// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.25;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";

// Patch verification for the Allbridge CCTP phantom deposit (Base, Aug 2026).
//
// The fix (patch/fix.diff): CCTPTokenMessenger.receiveCctpMessage() requires the CCTP
// header recipient (message[76:108]) to be Circle's TokenMessengerV2 (the messenger's
// TOKEN_MESSENGER immutable). Only TokenMessengerV2 mints USDC when MessageTransmitterV2
// delivers a message; a generic sendMessage addressed anywhere else moves no value and is
// no longer credited. The patched runtime in patch/runtime/<address>.hex is the patched
// source (patch/src/...) compiled with the on-chain contract's exact compiler settings,
// immutables carried over; it is built by crypto-training's scripts/build-poc-patch.mjs
// and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline:
//   _shared/run_poc.sh 2026-08-AllbridgeCctpPhantomDeposit_exp --match-path test/2026-08-AllbridgeCctpPhantomDeposit_patch.sol -vv

interface IMessengerP {
    function receiveCctpMessage(bytes calldata message, bytes calldata attestation) external;
    function receivedMessages(bytes32 messageHash) external view returns (uint256);
    function TOKEN_MESSENGER() external view returns (address);
    function MESSAGE_TRANSMITTER() external view returns (address);
    function domainToChainId(uint32 domain) external view returns (uint32);
}

interface IRouterP {
    function receiveToken(
        uint256 normalizedAmount,
        uint256 _nonce,
        uint32 sourceChain,
        bytes32 destinationToken,
        bytes32 recipient,
        address swapAddr,
        address tokenMessengersAddr,
        uint256 minSwapAmount
    ) external;
    function CHAIN_ID() external view returns (uint32);
}

contract AllbridgeCctpPhantomDepositPatchTest is Test {
    address constant ATTACKER = 0x2419432344b0B892E592b2601B98eaE702Ba360e;
    address constant HARNESS = 0xb6fBDFA5F3CBEB139D4ccE86D92F4ac8687B16c0;
    address constant ROUTER = 0xaA119F7442eCC28b9a8F236707ADA8362CFF24fF;
    address constant MESSENGER = 0xf9B710E427bf4D93598E0F80A84de22C7Ad9B577;
    address constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    uint256 constant FORK_BLOCK = 50_157_344; // same block as the PoC
    bytes32 constant HOOK_HASH = 0xe15a0288fb4a60804a866655fdf08a6d3e51c3ca58f5d400e8620e7069aac52e;
    string constant PATCHED_RUNTIME = "patch/runtime/0xf9b710e427bf4d93598e0f80a84de22c7ad9b577.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8548", FORK_BLOCK);
        vm.label(ATTACKER, "Attacker EOA");
        vm.label(HARNESS, "Exploit harness");
        vm.label(ROUTER, "Allbridge Router");
        vm.label(MESSENGER, "CCTPTokenMessenger");
        vm.label(USDC, "USDC");
    }

    function _applyPatch() internal {
        vm.etch(MESSENGER, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The historical attack tx, exactly as test/AllbridgeCctpPhantomDeposit_exp.sol replays it.
    function _attack() internal returns (bool ok, bytes memory ret) {
        bytes memory data = vm.parseBytes(vm.readFile("test/fixtures/attack_calldata.hex"));
        vm.startPrank(ATTACKER, ATTACKER);
        (ok, ret) = HARNESS.call(data);
        vm.stopPrank();
    }

    /// Control: the unpatched messenger books the phantom credit and the router is drained.
    function test_vulnerable_routerDrained() public {
        uint256 routerBefore = IERC20(USDC).balanceOf(ROUTER);
        uint256 harnessBefore = IERC20(USDC).balanceOf(HARNESS);
        (bool ok,) = _attack();
        assertTrue(ok, "historical attack should succeed on the original code");
        uint256 profit = IERC20(USDC).balanceOf(HARNESS) - harnessBefore;
        emit log_named_decimal_uint("vulnerable: router USDC before", routerBefore, 6);
        emit log_named_decimal_uint("vulnerable: router USDC after", IERC20(USDC).balanceOf(ROUTER), 6);
        emit log_named_decimal_uint("vulnerable: harness profit", profit, 6);
        assertGe(profit, 189_000e6, "attacker profits");
        assertLt(IERC20(USDC).balanceOf(ROUTER), 2_000e6, "router drained");
        assertEq(IMessengerP(MESSENGER).receivedMessages(HOOK_HASH), 1_000_000e6, "phantom 1M credit booked");
    }

    /// Patched: the same attack tx reverts; no credit is booked and the router keeps its USDC.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 routerBefore = IERC20(USDC).balanceOf(ROUTER);
        uint256 harnessBefore = IERC20(USDC).balanceOf(HARNESS);
        bytes memory data = vm.parseBytes(vm.readFile("test/fixtures/attack_calldata.hex"));

        vm.startPrank(ATTACKER, ATTACKER);
        vm.expectRevert(bytes("Invalid message recipient"));
        (bool ok,) = HARNESS.call(data);
        vm.stopPrank();
        assertFalse(ok, "the attack tx reverts");

        emit log_named_decimal_uint("patched: router USDC before", routerBefore, 6);
        emit log_named_decimal_uint("patched: router USDC after", IERC20(USDC).balanceOf(ROUTER), 6);
        assertEq(IERC20(USDC).balanceOf(ROUTER), routerBefore, "router keeps its USDC");
        assertEq(IERC20(USDC).balanceOf(HARNESS), harnessBefore, "attacker gains nothing");
        assertEq(IMessengerP(MESSENGER).receivedMessages(HOOK_HASH), 0, "no phantom credit");
    }

    /// Patched: the attested forged message, submitted directly, is rejected because its
    /// header recipient is the harness, not Circle's TokenMessengerV2. The check runs
    /// before receiveMessage, so no credit is written.
    function test_patched_genericMessageRejected() public {
        _applyPatch();
        bytes memory message = vm.parseBytes(vm.readFile("test/fixtures/message.hex"));
        bytes memory attestation = vm.parseBytes(vm.readFile("test/fixtures/attestation.hex"));
        vm.expectRevert(bytes("Invalid message recipient"));
        IMessengerP(MESSENGER).receiveCctpMessage(message, attestation);
        assertEq(IMessengerP(MESSENGER).receivedMessages(HOOK_HASH), 0, "no credit");
    }

    /// Patched: a correctly addressed CCTP burn message is still credited and redeemable.
    /// Circle's attestation check is mocked (we cannot sign a new message), so the mocked
    /// transmitter stands in for MessageTransmitterV2 + TokenMessengerV2; everything
    /// Allbridge-side (messenger parsing, sender check, credit, Router.receiveToken) is real.
    function test_patched_honestMessageCreditedAndRedeemed() public {
        _applyPatch();
        IMessengerP m = IMessengerP(MESSENGER);
        address alice = makeAddr("alice");
        uint32 sourceChain = m.domainToChainId(7); // Polygon domain, as in the forged message
        uint256 amount = 100e6; // 100 USDC burned on the source chain
        uint256 normalized = 100e9; // Router's 9-decimal system amount
        uint256 nonce = 777;
        bytes32 hash = keccak256(
            abi.encodePacked(
                nonce,
                bytes32(uint256(uint160(alice))),
                bytes32(uint256(uint160(USDC))),
                normalized,
                sourceChain,
                IRouterP(ROUTER).CHAIN_ID()
            )
        );

        // Same layout as the attested message, but a genuine burn: header recipient =
        // Circle TokenMessengerV2, mintRecipient = Router, amount 100 USDC, own hookData.
        bytes memory message = vm.parseBytes(vm.readFile("test/fixtures/message.hex"));
        _put(message, 76, bytes32(uint256(uint160(m.TOKEN_MESSENGER()))));
        _put(message, 152, bytes32(uint256(uint160(USDC))));
        _put(message, 184, bytes32(uint256(uint160(ROUTER))));
        _put(message, 216, bytes32(amount));
        _put(message, 376, hash);

        vm.mockCall(
            m.MESSAGE_TRANSMITTER(),
            abi.encodeWithSelector(bytes4(keccak256("receiveMessage(bytes,bytes)"))),
            abi.encode(true)
        );
        m.receiveCctpMessage(message, hex"");
        assertEq(m.receivedMessages(hash), amount, "honest deposit credited");

        uint256 routerBefore = IERC20(USDC).balanceOf(ROUTER);
        vm.prank(alice);
        IRouterP(ROUTER).receiveToken(
            normalized, nonce, sourceChain, bytes32(uint256(uint160(USDC))), bytes32(uint256(uint160(alice))),
            address(0), MESSENGER, 0
        );
        emit log_named_decimal_uint("patched: alice received USDC", IERC20(USDC).balanceOf(alice), 6);
        assertEq(IERC20(USDC).balanceOf(alice), 99.9e6, "100 USDC minus the 10 bp fee");
        assertEq(routerBefore - IERC20(USDC).balanceOf(ROUTER), 99.9e6, "router paid out once");
    }

    function _put(bytes memory b, uint256 off, bytes32 v) internal pure {
        assembly {
            mstore(add(add(b, 32), off), v)
        }
    }
}
