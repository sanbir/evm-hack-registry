// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";
import {MureDistributionExploit} from "./2026-05-MureDistribution.sol";

// Patch verification for the MureDistribution forged-signer drain (May 2026).
//
// The fix (patch/fix.diff) is Mure's own post-incident implementation
// 0xc35c629d68ea3ba30ce5d0842a3b6d34362c7cd8: _distribute() verifies the signature
// against `signer`, a field appended to the ERC-7201 storage struct and set once by
// reinitialize(address) (reinitializer(2)), instead of the `signer` returned by the
// caller-supplied `source.poolState(...)`. The patched runtime in
// patch/runtime/<address>.hex is that source compiled with the on-chain contract's
// exact settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is
// the same code the EVM Playground runs in "Patched" mode. The proxy delegatecalls
// into the logic address 0xEc9C…4137, which is what gets etched.
//
// Run: _shared/run_poc.sh 2026-05-MureDistribution_exp --match-path test/MureDistribution_patch.sol -vv

interface IQuest {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
}

interface IMureDistributionReal {
    struct DistributionRecord {
        address token;
        address source;
        address repository;
        address depositor;
        string poolName;
        uint256 amount;
        uint256 deadline;
    }

    function distribute(DistributionRecord calldata distribution, address to, bytes calldata signature) external;
    function nonce(address depositor) external view returns (uint24);
    function reinitialize(address signer) external;
    function eip712Domain()
        external
        view
        returns (
            bytes1 fields,
            string memory name,
            string memory version,
            uint256 chainId,
            address verifyingContract,
            bytes32 salt,
            uint256[] memory extensions
        );
}

/// Stand-in for a Mure pool contract: it only has to pass the ERC-165 `PoolMetadata`
/// check in the `distributable` modifier. After the fix its `poolState()` is never read.
contract HonestPoolSource {
    function supportsInterface(bytes4 id) external pure returns (bool) {
        return id == 0x01ffc9a7 || id == 0x10704b42; // ERC-165, PoolMetadata
    }
}

contract MureDistributionPatchTest is Test {
    uint256 constant FORK_BLOCK = 25_141_106;
    uint256 constant TX_TIMESTAMP = 1_779_336_287;
    address constant ATTACKER = 0x08096e9ae70D7C5F2707b203A7801b75d1412156;
    address constant VICTIM = 0x29b0a315924E05aC0c898a63D96daA33CfD1cAc7;
    IMureDistributionReal constant PROXY = IMureDistributionReal(0x365083717eFB17F3895290BA38f20F568C7A4D8a);
    address constant LOGIC = 0xEc9C8e3B9CBE8888D9095dBC97B22c0Da6Cc4137;
    IQuest constant QUEST = IQuest(0x1Fc122FE8b6Fa6b8598799baF687539b5D3B2783);
    // Mure's real signer and the upgrade sender, from the fix tx 0x81e103b6…413f
    // (upgradeToAndCall(0xc35c629d…, reinitialize(0x999071f1…c2d1)), block 25,179,281).
    address constant MURE_SIGNER = 0x999071f154429A826277341f8d88E7AD7111C2d1;
    address constant MURE_ADMIN = 0x80922Fd8cDc39aD594C1DAc15f36D0aaAFE6D47f;
    uint256 constant DRAINED_QUEST = 4_848_683_803_036;
    bytes32 constant DISTRIBUTION_HASH = 0xc947aa90aaf074203df95a7de07adb71025f14e165fb180a3c83663110a02ce1;
    string constant PATCHED_RUNTIME = "patch/runtime/0xec9c8e3b9cbe8888d9095dbc97b22c0da6cc4137.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.warp(TX_TIMESTAMP);
        vm.deal(ATTACKER, 0);
        vm.label(address(PROXY), "MureDistribution Proxy");
        vm.label(LOGIC, "MureDistribution logic");
        vm.label(VICTIM, "Victim");
        vm.label(address(QUEST), "QUEST");
    }

    /// Etch the patched logic, then do what Mure's upgradeToAndCall did: reinitialize(signer).
    function _applyPatch(address signer) internal {
        vm.etch(LOGIC, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
        vm.prank(MURE_ADMIN);
        PROXY.reinitialize(signer);
    }

    /// The Playground's exploit contract (test/2026-05-MureDistribution.sol), same calls as the PoC.
    function _attack() internal returns (MureDistributionExploit exploit) {
        exploit = new MureDistributionExploit(ATTACKER);
        vm.prank(ATTACKER);
        exploit.attack();
    }

    function _domainSeparator() internal view returns (bytes32) {
        (, string memory name, string memory version, uint256 chainId, address verifying,,) = PROXY.eip712Domain();
        return keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256(bytes(name)),
                keccak256(bytes(version)),
                chainId,
                verifying
            )
        );
    }

    /// EIP-712 digest of `_hashDistribution()`; all fields are static, so the struct
    /// encoding is split in two halves to stay under the stack limit.
    function _digest(IMureDistributionReal.DistributionRecord memory d, address to) internal view returns (bytes32) {
        bytes memory head =
            abi.encode(DISTRIBUTION_HASH, d.token, d.source, keccak256(bytes(d.poolName)), d.repository);
        bytes memory tail = abi.encode(d.depositor, to, d.amount, d.deadline, uint256(PROXY.nonce(d.depositor)));
        bytes32 structHash = keccak256(bytes.concat(head, tail));
        return keccak256(abi.encodePacked("\x19\x01", _domainSeparator(), structHash));
    }

    function _record(address source, address depositor, uint256 amount)
        internal
        view
        returns (IMureDistributionReal.DistributionRecord memory)
    {
        return IMureDistributionReal.DistributionRecord({
            token: address(QUEST),
            source: source,
            repository: VICTIM, // a wallet that has approved the distributor, as a pool treasury would
            depositor: depositor,
            poolName: "quest",
            amount: amount,
            deadline: block.timestamp + 1 hours
        });
    }

    /// Control: on the original logic the forged source/signer drains the victim's QUEST.
    function test_vulnerable_forgedSignerDrainsApprovedWallet() public {
        uint256 victimBefore = QUEST.balanceOf(VICTIM);
        _attack();
        emit log_named_decimal_uint("vulnerable: victim QUEST lost", victimBefore - QUEST.balanceOf(VICTIM), 6);
        emit log_named_decimal_uint("vulnerable: attacker ETH profit", ATTACKER.balance, 18);
        assertEq(victimBefore - QUEST.balanceOf(VICTIM), DRAINED_QUEST, "victim drained");
        assertGt(ATTACKER.balance, 5 ether, "attacker profit");
    }

    /// Patched (with Mure's real signer stored): the same attack reverts with Unauthorized().
    function test_patched_exploitBlocked() public {
        _applyPatch(MURE_SIGNER);
        uint256 victimBefore = QUEST.balanceOf(VICTIM);
        uint256 allowanceBefore = QUEST.allowance(VICTIM, address(PROXY));
        MureDistributionExploit exploit = new MureDistributionExploit(ATTACKER);

        vm.prank(ATTACKER);
        vm.expectRevert(abi.encodeWithSignature("Unauthorized()"));
        exploit.attack();

        emit log_named_decimal_uint("patched: victim QUEST", QUEST.balanceOf(VICTIM), 6);
        emit log_named_decimal_uint("patched: attacker ETH", ATTACKER.balance, 18);
        assertEq(QUEST.balanceOf(VICTIM), victimBefore, "victim keeps its QUEST");
        assertEq(QUEST.allowance(VICTIM, address(PROXY)), allowanceBefore, "allowance untouched");
        assertEq(ATTACKER.balance, 0, "attacker gains nothing");
    }

    /// Patched, signer not yet set (the Playground's state at the fork block): still Unauthorized().
    function test_patched_unsetSignerApprovesNothing() public {
        vm.etch(LOGIC, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
        uint256 victimBefore = QUEST.balanceOf(VICTIM);
        MureDistributionExploit exploit = new MureDistributionExploit(ATTACKER);
        vm.prank(ATTACKER);
        vm.expectRevert(abi.encodeWithSignature("Unauthorized()"));
        exploit.attack();
        assertEq(QUEST.balanceOf(VICTIM), victimBefore, "victim keeps its QUEST");
    }

    /// Patched: a distribution signed by the stored signer still pays out, once.
    function test_patched_signedDistributionStillWorks() public {
        (address signer, uint256 signerKey) = makeAddrAndKey("mure-signer");
        _applyPatch(signer);
        HonestPoolSource pool = new HonestPoolSource();
        address alice = makeAddr("alice");
        uint256 amount = 1_000e6; // 1,000 QUEST

        IMureDistributionReal.DistributionRecord memory d = _record(address(pool), alice, amount);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerKey, _digest(d, alice));
        bytes memory sig = abi.encodePacked(r, s, v);

        uint256 victimBefore = QUEST.balanceOf(VICTIM);
        PROXY.distribute(d, alice, sig);
        assertEq(QUEST.balanceOf(alice), amount, "depositor received the signed amount");
        assertEq(QUEST.balanceOf(VICTIM), victimBefore - amount, "repository debited");
        assertEq(PROXY.nonce(alice), 1, "nonce advanced");

        // The same signature cannot be replayed: the nonce is part of the signed hash.
        vm.expectRevert(abi.encodeWithSignature("Unauthorized()"));
        PROXY.distribute(d, alice, sig);
    }

    /// Patched: a signature from any other key (or an ERC-1271 contract) is rejected,
    /// and the stored signer cannot be replaced once set.
    function test_patched_otherSignerRejected() public {
        (address signer,) = makeAddrAndKey("mure-signer");
        _applyPatch(signer);
        (, uint256 otherKey) = makeAddrAndKey("not-the-signer");
        HonestPoolSource pool = new HonestPoolSource();
        address mallory = makeAddr("mallory");

        IMureDistributionReal.DistributionRecord memory d = _record(address(pool), mallory, 1_000e6);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(otherKey, _digest(d, mallory));
        vm.expectRevert(abi.encodeWithSignature("Unauthorized()"));
        PROXY.distribute(d, mallory, abi.encodePacked(r, s, v));

        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSignature("InvalidInitialization()"));
        PROXY.reinitialize(mallory);
    }
}
