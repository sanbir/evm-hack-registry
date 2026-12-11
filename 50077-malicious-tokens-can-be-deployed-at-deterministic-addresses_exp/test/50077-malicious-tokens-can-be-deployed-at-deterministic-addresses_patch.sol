// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Create2Factory binds the salt
// to the caller (salt = keccak256(abi.encode(msg.sender, salt))) in both deploy() and
// computeAddress(), so a token's address depends on who deploys it. This implements OP Labs'
// documented mitigation (deploy SuperchainERC20s with CREATE2 from an account you control).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/50077-malicious-tokens-can-be-deployed-at-deterministic-addresses.sol";

// Patch verification for finding 50077 (malicious tokens at deterministic addresses).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/50077-malicious-tokens-can-be-deployed-at-deterministic-addresses_exp.sol.
//
// Run offline: forge test --offline -vv
contract MaliciousDeterministicTokenPatchTest is Test {
    /// Same attack, patched factory: the attacker's identical deployment lands at a different
    /// address than the one the honest project reserved, so the run reverts and nobody holds
    /// any token at the canonical address.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Create2Factory factory = e.factory();
        HonestProject honest = e.honest();
        Attacker attacker = e.attacker();
        bytes memory initCode =
            abi.encodePacked(type(SuperchainUSDC).creationCode, abi.encode(address(e.bridge())));

        vm.expectRevert(bytes("CREATE2 address was not deployer-independent"));
        e.run();

        // The whole run was rolled back: no canonical token exists and nothing was minted.
        address canonical = honest.predictTokenAddress(factory, e.SALT(), initCode);
        assertEq(canonical.code.length, 0, "canonical address still empty");
        assertEq(e.canonicalToken(), address(0), "run state rolled back");
        assertEq(e.attackerDeployed(), address(0), "run state rolled back");

        // The attacker's step on its own: identical init code, same factory, same salt, but a
        // different caller => a different address. Its 100M sit on a token that is NOT the
        // honest project's canonical token.
        address attackerToken = attacker.claimCanonicalToken(factory, e.SALT(), initCode);
        assertTrue(attackerToken != canonical, "attacker cannot occupy the canonical address");
        assertEq(SuperchainUSDC(attackerToken).balanceOf(address(attacker)), 100_000_000e18, "own token only");
        assertEq(canonical.code.length, 0, "canonical address still empty after the attacker's deploy");

        emit log_named_address("Honest canonical token address", canonical);
        emit log_named_address("Attacker's identical deployment", attackerToken);
    }

    /// The honest flow still works: the deployer predicts its own address, deploys there,
    /// initializes the supply, and the bridge burns on send and mints on relay as before.
    function test_patched_honestDeployAndBridgeStillWork() public {
        Create2Factory factory = new Create2Factory();
        SuperchainTokenBridge bridge = new SuperchainTokenBridge(address(this)); // this = messenger
        bytes memory initCode = abi.encodePacked(type(SuperchainUSDC).creationCode, abi.encode(address(bridge)));
        bytes32 salt = bytes32(uint256(1));

        address predicted = factory.computeAddress(salt, keccak256(initCode));
        address deployed = factory.deploy(0, salt, initCode);
        assertEq(deployed, predicted, "deployer gets the address it predicted");

        SuperchainUSDC token = SuperchainUSDC(deployed);
        token.initialize();
        assertEq(token.balanceOf(address(this)), 100_000_000e18, "honest owns the supply");
        vm.expectRevert(bytes("already initialized"));
        token.initialize();

        // Cross-chain transfer through the bridge: burn on send, mint on relay.
        address recipient = makeAddr("recipient");
        bytes memory message = bridge.sendERC20(deployed, recipient, 10_000_000e18);
        assertEq(token.balanceOf(address(this)), 90_000_000e18, "sent amount burned");
        assertEq(token.totalSupply(), 90_000_000e18, "supply after burn");

        (bool ok,) = address(bridge).call(message); // delivered by the messenger
        assertTrue(ok, "relay succeeds");
        assertEq(token.balanceOf(recipient), 10_000_000e18, "relayed amount minted");
        assertEq(token.totalSupply(), 100_000_000e18, "supply restored");
    }

    /// The same deployer gets the same address on every chain (factory at the same address,
    /// same salt, same init code), which is what the bridge relies on.
    function test_patched_sameDeployerSameAddressDifferentDeployerNot() public {
        Create2Factory factory = new Create2Factory();
        bytes memory initCode = abi.encodePacked(type(SuperchainUSDC).creationCode, abi.encode(address(0xB1D9E)));
        bytes32 salt = bytes32(0);
        address alice = makeAddr("alice");
        address mallory = makeAddr("mallory");

        uint256 snap = vm.snapshotState();
        vm.prank(alice);
        address aliceChainA = factory.deploy(0, salt, initCode);
        vm.revertToState(snap); // "another chain": same factory, fresh state
        vm.prank(alice);
        address aliceChainB = factory.deploy(0, salt, initCode);
        assertEq(aliceChainA, aliceChainB, "same deployer => same address on every chain");

        vm.revertToState(snap);
        vm.prank(mallory);
        address malloryChainB = factory.deploy(0, salt, initCode);
        assertTrue(malloryChainB != aliceChainA, "another deployer cannot take that address");
    }
}
