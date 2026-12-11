// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.23;

import "forge-std/Test.sol";
import "./UnknownHack_exp.sol";

// Patch verification for The Sandbox SAND OFT (Base, Aug 2026) delegate hijack.
//
// The fix (patch/fix.diff): approveAndCall() and paidCall() check a new
// _isCallTargetAllowed(target) hook before the low-level call; OFTSand overrides it to
// reject its own LayerZero endpoint. The patched runtime in patch/runtime/<address>.hex is
// the patched source (patch/src/...) compiled with the on-chain contract's exact compiler
// settings, immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// The attack is the unchanged UnknownHackExploit from test/UnknownHack_exp.sol.
//
// Run offline: _shared/run_poc.sh 2026-08-UnknownHack_exp --match-path test/UnknownHack_patch.sol -vv

interface IOFTSandFull {
    function approveAndCall(address target, uint256 amount, bytes calldata data) external payable returns (bytes memory);
    function paidCall(address target, uint256 amount, bytes calldata data) external payable returns (bytes memory);
    function balanceOf(address) external view returns (uint256);
    function allowance(address owner, address spender) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

/// An ordinary approveAndCall target: pulls the approved SAND from the caller.
contract SandSpender {
    function pull(address from, uint256 amount) external returns (uint256) {
        IOFTSandFull(msg.sender).transferFrom(from, address(this), amount);
        return amount;
    }
}

contract UnknownHackPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xac531eb26ca1d21b85126de8fb87e80e09002dcf.hex";
    IOFTSandFull constant TOKEN = IOFTSandFull(SAND);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8548", FORK_BLOCK);
        vm.label(SAND, "OFTSand");
        vm.label(ENDPOINT, "LayerZero EndpointV2");
        vm.label(RECEIVE_ULN, "ReceiveUln302");
        vm.label(ATTACKER, "Attacker EOA");
    }

    function _applyPatch() internal {
        vm.etch(SAND, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original code the same attack hijacks the delegate and mints 10M SAND.
    function test_vulnerable_unbackedMint() public {
        uint256 balBefore = TOKEN.balanceOf(ATTACKER);
        uint256 supplyBefore = TOKEN.totalSupply();

        UnknownHackExploit exploit = new UnknownHackExploit();
        exploit.attack();

        uint256 minted = TOKEN.balanceOf(ATTACKER) - balBefore;
        emit log_named_address("vulnerable: endpoint delegate of OFTSand", IEndpointV2(ENDPOINT).delegates(SAND));
        emit log_named_decimal_uint("vulnerable: unbacked SAND minted", minted, 18);
        assertEq(IEndpointV2(ENDPOINT).delegates(SAND), address(exploit), "delegate hijacked");
        assertEq(minted, 10_000_000 ether, "10M SAND minted");
        assertEq(TOKEN.totalSupply() - supplyBefore, minted, "supply inflated");
    }

    /// The patched contract: the same attack reverts at approveAndCall; nothing changes.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 balBefore = TOKEN.balanceOf(ATTACKER);
        uint256 supplyBefore = TOKEN.totalSupply();
        address delegateBefore = IEndpointV2(ENDPOINT).delegates(SAND);

        UnknownHackExploit exploit = new UnknownHackExploit();
        vm.expectRevert(abi.encodeWithSignature("CallTargetNotAllowed()"));
        exploit.attack();

        emit log_named_address("patched: endpoint delegate of OFTSand", IEndpointV2(ENDPOINT).delegates(SAND));
        emit log_named_decimal_uint("patched: attacker SAND", TOKEN.balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("patched: totalSupply", TOKEN.totalSupply(), 18);
        assertEq(IEndpointV2(ENDPOINT).delegates(SAND), delegateBefore, "delegate unchanged");
        assertTrue(delegateBefore != address(exploit), "exploit is not the delegate");
        assertEq(TOKEN.balanceOf(ATTACKER), balBefore, "no SAND minted to the attacker");
        assertEq(TOKEN.totalSupply(), supplyBefore, "supply unchanged");
    }

    /// paidCall is the same primitive; it is blocked from reaching the endpoint too.
    function test_patched_paidCallToEndpointBlocked() public {
        _applyPatch();
        address delegateBefore = IEndpointV2(ENDPOINT).delegates(SAND);
        address eve = makeAddr("eve");
        vm.prank(eve);
        vm.expectRevert(abi.encodeWithSignature("CallTargetNotAllowed()"));
        TOKEN.paidCall(ENDPOINT, 0, abi.encodeWithSelector(IEndpointV2.setDelegate.selector, eve, bytes32(0)));
        assertEq(IEndpointV2(ENDPOINT).delegates(SAND), delegateBefore, "delegate unchanged");
    }

    /// approveAndCall / paidCall still work for an ordinary spender contract.
    function test_patched_approveAndCallStillWorks() public {
        _applyPatch();
        address alice = makeAddr("alice");
        vm.prank(ATTACKER); // any SAND holder; funds alice for the test
        TOKEN.transfer(alice, 1_000 ether);
        SandSpender spender = new SandSpender();

        vm.prank(alice);
        bytes memory ret =
            TOKEN.approveAndCall(address(spender), 100 ether, abi.encodeCall(SandSpender.pull, (alice, 100 ether)));
        assertEq(abi.decode(ret, (uint256)), 100 ether, "call returned");
        assertEq(TOKEN.balanceOf(address(spender)), 100 ether, "spender pulled 100 SAND");
        assertEq(TOKEN.balanceOf(alice), 900 ether, "alice paid 100 SAND");

        vm.prank(alice);
        TOKEN.paidCall(address(spender), 50 ether, abi.encodeCall(SandSpender.pull, (alice, 50 ether)));
        assertEq(TOKEN.balanceOf(address(spender)), 150 ether, "paidCall pulled 50 SAND");
        assertEq(TOKEN.balanceOf(alice), 850 ether, "alice paid 50 more SAND");
    }
}
